import ArgumentParser
import AVFoundation
import CryptoKit
import CoreVideo
import Darwin
import Foundation
import ImageIO

/// Product-neutral, process-isolated offline producer. Unlike ScreenCaptureKit,
/// a render engine owns its frame clock; AppStage owns Case selection, artifact
/// validation, and atomic reporting. Editing remains outside this command.
struct CaptureOfflineCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "capture-offline", abstract: "Run a Host-owned offline rendering Case and validate its artifacts.")
    @Option(help: "Host-owned JSON catalog path.") var catalog: String
    @Option(help: "Exact Case identifier.") var caseID: String
    @Option(help: "New or empty output directory.") var outputDir: String

    func run() async throws {
        let file = URL(fileURLWithPath: catalog).standardizedFileURL
        let plan = try JSONDecoder().decode(OfflineCatalog.self, from: Data(contentsOf: file))
        try plan.validate()
        guard let entry = plan.cases.first(where: { $0.id == caseID }) else { throw ValidationError("Unknown offline Case: \(caseID)") }
        let root = file.deletingLastPathComponent()
        let executable = root.appendingPathComponent(entry.executable).standardizedFileURL.resolvingSymlinksInPath()
        guard executable.path.hasPrefix(root.resolvingSymlinksInPath().path + "/"), FileManager.default.isExecutableFile(atPath: executable.path) else { throw ValidationError("Producer must be an executable within the Host catalog directory.") }
        let output = URL(fileURLWithPath: outputDir, isDirectory: true).standardizedFileURL
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        guard try FileManager.default.contentsOfDirectory(atPath: output.path).isEmpty else { throw ValidationError("Output directory must be empty.") }
        let manifest = output.appendingPathComponent("manifest.json")
        let log = output.appendingPathComponent("producer.log")
        var report = OfflineManifest(host: plan.host, caseID: entry.id, frameRate: entry.frameRate, status: "running", artifacts: [], error: nil)
        try report.write(to: manifest)
        do {
            guard FileManager.default.createFile(atPath: log.path, contents: nil) else { throw ValidationError("Cannot create producer log.") }
            let handle = try FileHandle(forWritingTo: log)
            defer { try? handle.close() }
            let process = Process()
            process.executableURL = executable
            process.currentDirectoryURL = root
            process.arguments = entry.arguments + [output.path]
            process.standardOutput = handle
            process.standardError = handle
            try process.run()
            // Cancellation and timeouts must not wait indefinitely for a Host
            // that ignores TERM. The Host owns cleanup of child processes.
            defer { Self.stopProducer(process) }
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(entry.timeoutSeconds)
            while process.isRunning && clock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            if process.isRunning { Self.stopProducer(process); throw ValidationError("Offline producer timed out.") }
            guard process.terminationStatus == 0 else { throw ValidationError("Offline producer failed (\(process.terminationStatus)); see producer.log.") }
            for expected in entry.artifacts {
                report.artifacts.append(try await OfflineArtifact.validate(expected, directory: output, frameRate: entry.frameRate))
            }
            report.status = "completed"
            try report.write(to: manifest)
            print("Offline Case completed: \(entry.id) — \(report.artifacts.count) validated artifacts")
        } catch {
            report.status = "failed"
            report.error = String(describing: error)
            try? report.write(to: manifest)
            throw error
        }
    }

    private static func stopProducer(_ process: Process) {
        guard process.isRunning else { return }
        let clock = ContinuousClock()
        let pid = process.processIdentifier
        process.terminate()
        let grace = clock.now + .milliseconds(500)
        while process.isRunning && clock.now < grace { usleep(20_000) }
        guard process.isRunning else { return }
        _ = Darwin.kill(pid, SIGKILL)
        // Never call an unbounded wait on a failed producer, even if the
        // kernel is slow to reap it. SIGKILL cannot be ignored by user code.
        let killGrace = clock.now + .milliseconds(500)
        while process.isRunning && clock.now < killGrace { usleep(20_000) }
    }
}

struct OfflineCatalog: Codable {
    let schemaVersion: Int
    let host: String
    let cases: [Entry]
    struct Entry: Codable {
        let id: String
        let executable: String
        let arguments: [String]
        let frameRate: Int
        let timeoutSeconds: Int
        let artifacts: [Expected]
    }
    struct Expected: Codable {
        let name: String
        let kind: String
        let width: Int?
        let height: Int?
        let frameCount: Int?
    }
    func validate() throws {
        guard schemaVersion == 1, !host.isEmpty, !cases.isEmpty,
              Set(cases.map(\.id)).count == cases.count else { throw ValidationError("Invalid offline catalog metadata.") }
        for entry in cases {
            guard !entry.id.isEmpty, !entry.executable.hasPrefix("/"), (1...60).contains(entry.frameRate), (1...600).contains(entry.timeoutSeconds), !entry.artifacts.isEmpty,
                  Set(entry.artifacts.map(\.name)).count == entry.artifacts.count else { throw ValidationError("Invalid offline Case metadata.") }
            for artifact in entry.artifacts {
                guard !artifact.name.isEmpty, artifact.name == URL(fileURLWithPath: artifact.name).lastPathComponent,
                      ![".", "..", "manifest.json", "producer.log"].contains(artifact.name), ["video", "image", "metadata"].contains(artifact.kind),
                      artifact.kind == "metadata" || ((artifact.width ?? 0) > 0 && (artifact.height ?? 0) > 0), artifact.kind != "video" || (artifact.frameCount ?? 0) > 0 else { throw ValidationError("Invalid artifact contract: \(artifact.name)") }
            }
        }
    }
}

struct OfflineManifest: Encodable {
    let schemaVersion = 4
    let producer = "offline-host"
    let host: String
    let caseID: String
    let frameRate: Int
    var status: String
    var artifacts: [OfflineArtifact]
    var error: String?
    func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

struct OfflineArtifact: Codable {
    let name: String
    let kind: String
    let bytes: Int
    let sha256: String
    let width: Int?
    let height: Int?
    let frameCount: Int?
    static func validate(_ expected: OfflineCatalog.Expected, directory: URL, frameRate: Int) async throws -> Self {
        let url = directory.appendingPathComponent(expected.name)
        let resolved = url.resolvingSymlinksInPath()
        guard resolved.deletingLastPathComponent() == directory.resolvingSymlinksInPath(), URL(fileURLWithPath: resolved.path).lastPathComponent == expected.name else { throw ValidationError("Artifact escaped output directory: \(expected.name)") }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard !data.isEmpty else { throw ValidationError("Empty artifact: \(expected.name)") }
        var width: Int?, height: Int?, frames: Int?
        switch expected.kind {
        case "metadata":
            guard try JSONSerialization.jsonObject(with: data) is [String: Any] else { throw ValidationError("Metadata must be a JSON object.") }
        case "image":
            guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw ValidationError("Undecodable image.") }
            width = image.width; height = image.height
        case "video":
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ValidationError("Missing video track.") }
            let size = try await track.load(.naturalSize)
            let rate = try await track.load(.nominalFrameRate)
            guard abs(Double(rate) - Double(frameRate)) < 0.01 else { throw ValidationError("Unexpected video frame rate: \(rate)") }
            width = Int(size.width); height = Int(size.height)
            // Decode every sample: duration alone is not proof of frame count.
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            guard reader.canAdd(output) else { throw ValidationError("Unable to read video frames.") }
            reader.add(output)
            guard reader.startReading() else { throw ValidationError("Unable to start reader.") }
            var timestamps = [Double]()
            while let sample = output.copyNextSampleBuffer() {
                timestamps.append(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample)))
            }
            guard reader.status == .completed, !timestamps.isEmpty else { throw ValidationError("Video is incomplete.") }
            timestamps.sort()
            let origin = timestamps[0]
            guard timestamps.enumerated().allSatisfy({ abs($0.element-origin-Double($0.offset)/Double(frameRate)) < 0.001 }) else {
                throw ValidationError("Video contains duplicated or missing frame timestamps.")
            }
            frames = timestamps.count
        default: throw ValidationError("Unknown artifact kind.")
        }
        guard width == expected.width, height == expected.height, frames == expected.frameCount else { throw ValidationError("Actual artifact dimensions/frame count differ from contract: \(expected.name), \(String(describing: width))×\(String(describing: height)), \(String(describing: frames)) frames") }
        return .init(name: expected.name, kind: expected.kind, bytes: data.count, sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), width: width, height: height, frameCount: frames)
    }
}
