import AppStage
import AppStageControl
import Foundation

@main
enum AppStageiOSProof {
    static let bundleIdentifier = "com.shiinalabs.appstage.iostesthost"
    static let scenarioID = StageScenarioID("ios-proof")

    static func main() async {
        do {
            try await run()
        } catch {
            fputs("iOS proof failed: \(error)\n", stderr)
            exit(1)
        }
    }

    static func run() async throws {
        let outputDirectory = URL(fileURLWithPath: argumentValue("--output-dir") ?? FileManager.default.currentDirectoryPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let repoRoot = URL(fileURLWithPath: argumentValue("--repo-root") ?? FileManager.default.currentDirectoryPath, isDirectory: true)
        let hostProject = repoRoot.appendingPathComponent("Fixtures/AppStageiOSTestHost/AppStageiOSTestHost.xcodeproj")
        let derivedData = repoRoot.appendingPathComponent("Fixtures/AppStageiOSTestHost/build")

        let simulator = try bootSimulator()
        log("simulator udid=\(simulator.udid) name=\(simulator.name) state=\(simulator.state)")

        try runProcess(
            "/usr/bin/xcodebuild",
            [
                "-project", hostProject.path,
                "-scheme", "AppStageiOSTestHost",
                "-destination", "platform=iOS Simulator,id=\(simulator.udid)",
                "-derivedDataPath", derivedData.path,
                "-configuration", "Debug",
                "CODE_SIGNING_ALLOWED=NO",
                "ARCHS=arm64",
                "ONLY_ACTIVE_ARCH=YES",
                "build",
            ]
        )

        let appURL = derivedData
            .appendingPathComponent("Build/Products/Debug-iphonesimulator/AppStageiOSTestHost.app")
        guard FileManager.default.fileExists(atPath: appURL.path) else {
            throw ProofError("Built iOS host was not found at \(appURL.path)")
        }

        _ = try? runProcess("/usr/bin/xcrun", ["simctl", "terminate", simulator.udid, bundleIdentifier])
        try runProcess("/usr/bin/xcrun", ["simctl", "install", simulator.udid, appURL.path])

        let token = try StageControlToken.generate()
        let sessionID = UUID()
        let controller = StageControlController(
            token: token,
            sessionID: sessionID,
            bundleIdentifier: bundleIdentifier
        )
        let port = try await controller.start()
        log("control listener port=\(port) session=\(sessionID.uuidString)")

        let stdoutURL = outputDirectory.appendingPathComponent("ios-host-stdout.txt")
        let stderrURL = outputDirectory.appendingPathComponent("ios-host-stderr.txt")
        FileManager.default.createFile(atPath: stdoutURL.path, contents: Data())
        FileManager.default.createFile(atPath: stderrURL.path, contents: Data())

        let launchArguments = [
            "simctl", "launch",
            "--terminate-running-process",
            "--stdout=\(stdoutURL.path)",
            "--stderr=\(stderrURL.path)",
            simulator.udid,
            bundleIdentifier,
            "--appstage-scenario", scenarioID.rawValue,
            "--appstage-control-host", "127.0.0.1",
            "--appstage-control-port", String(port),
            "--appstage-control-token", token,
            "--appstage-control-session", sessionID.uuidString,
        ]
        let launchOutput = try runProcess("/usr/bin/xcrun", launchArguments)
        log("simctl launch output: \(launchOutput.trimmingCharacters(in: .whitespacesAndNewlines))")
        guard let launchedPID = parseLaunchPID(launchOutput) else {
            throw ProofError("Could not parse PID from simctl launch output: \(launchOutput)")
        }
        log("simctl launch pid=\(launchedPID)")

        var hostLog = ""
        var hostPID: Int32?
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(150))
            hostLog = (try? String(contentsOf: stderrURL, encoding: .utf8)) ?? ""
            hostPID = parseHostPID(hostLog)
            if hostPID != nil { break }
        }
        log("host stderr after launch:\n\(hostLog)")
        if let hostPID {
            log("host getpid()=\(hostPID)")
        } else {
            log("host stderr did not include getpid(); handshake and on-screen PID remain the source of truth")
        }

        let argumentsFromLog = hostLog.contains("--appstage-control-port")
            && hostLog.contains(String(port))
            && hostLog.contains("--appstage-scenario")
            && hostLog.contains(scenarioID.rawValue)
        log("launch arguments present in host stderr: \(argumentsFromLog)")

        await controller.bindExpectedPID(launchedPID)
        var handshakeSucceeded = false
        var handshakeError: String?
        var pidCheck = "unknown"
        do {
            try await controller.waitForHandshake(timeout: .seconds(20))
            handshakeSucceeded = true
            pidCheck = hostPID == launchedPID || hostPID == nil
                ? "matched simctl launch PID \(launchedPID)"
                : "handshake accepted simctl PID \(launchedPID); host getpid()=\(hostPID!)"
            log("handshake succeeded; \(pidCheck)")
        } catch {
            handshakeError = String(describing: error)
            log("handshake failed with simctl PID \(launchedPID): \(handshakeError!)")
            if let hostPID, hostPID != launchedPID {
                pidCheck = "simctl launch PID \(launchedPID) did not match host getpid() \(hostPID)"
                log(pidCheck)
            } else {
                pidCheck = "handshake failed; simctl PID \(launchedPID); host getpid() \(hostPID.map(String.init) ?? "unavailable")"
            }
            throw ProofError("Handshake failed: \(handshakeError!)")
        }

        let listed = try await controller.request(.listScenarios)
        log("listed scenarios: \(listed.scenarios?.map(\.id.rawValue) ?? [])")
        guard listed.scenarios?.map(\.id) == [scenarioID] else {
            throw ProofError("Host did not advertise the expected Scenario")
        }
        let catalog = try await controller.request(.listCases)
        let caseID = StageCaseID(scenarioID.rawValue)
        guard catalog.captureCatalog?.cases == [
            StageCaseMetadata(id: caseID, scenarioID: scenarioID, displayName: "iOS Proof")
        ] else {
            throw ProofError("Host did not advertise the expected capture catalog")
        }
        log("listed capture case: \(caseID.rawValue)")
        _ = try await controller.request(.loadCase(caseID))
        _ = try await controller.request(.prepare)
        _ = try await controller.waitForEvent(.ready, timeout: .seconds(15))

        let beforeShot = outputDirectory.appendingPathComponent("ios-proof-before-play.png")
        try runProcess("/usr/bin/xcrun", ["simctl", "io", simulator.udid, "screenshot", beforeShot.path])

        let movieURL = outputDirectory.appendingPathComponent("ios-proof.mov")
        if FileManager.default.fileExists(atPath: movieURL.path) {
            try FileManager.default.removeItem(at: movieURL)
        }
        let recorder = Process()
        recorder.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        recorder.arguments = ["simctl", "io", simulator.udid, "recordVideo", "--codec=h264", "--force", movieURL.path]
        let recorderError = Pipe()
        recorder.standardError = recorderError
        recorder.standardOutput = Pipe()
        try recorder.run()
        try waitForRecordingStart(recorderError)

        _ = try await controller.request(.play)
        _ = try await controller.waitForEvent(.playing, timeout: .seconds(10))
        _ = try await controller.waitForEvent(.finished, timeout: .seconds(20))
        try await Task.sleep(for: .milliseconds(400))

        recorder.interrupt()
        recorder.waitUntilExit()
        log("recordVideo exit=\(recorder.terminationStatus) path=\(movieURL.path)")

        let afterShot = outputDirectory.appendingPathComponent("ios-proof-after-play.png")
        try runProcess("/usr/bin/xcrun", ["simctl", "io", simulator.udid, "screenshot", afterShot.path])

        await controller.close()
        _ = try? runProcess("/usr/bin/xcrun", ["simctl", "terminate", simulator.udid, bundleIdentifier])

        hostLog = (try? String(contentsOf: stderrURL, encoding: .utf8)) ?? hostLog
        if hostPID == nil { hostPID = parseHostPID(hostLog) }
        let argumentsReachedHost = argumentsFromLog
            || (hostLog.contains("--appstage-control-port") && hostLog.contains(String(port)))
            || handshakeSucceeded
        let movieSize = (try? FileManager.default.attributesOfItem(atPath: movieURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        let report = """
        simulator=\(simulator.name) udid=\(simulator.udid)
        simctlPID=\(launchedPID)
        hostPID=\(hostPID.map(String.init) ?? "unavailable")
        argumentsReachedHost=\(argumentsReachedHost)
        handshakeSucceeded=\(handshakeSucceeded)
        pidCheck=\(pidCheck)
        movie=\(movieURL.path) bytes=\(movieSize)
        screenshotBefore=\(beforeShot.path)
        screenshotAfter=\(afterShot.path)
        """
        let reportURL = outputDirectory.appendingPathComponent("ios-proof-report.txt")
        try report.write(to: reportURL, atomically: true, encoding: .utf8)
        print(report)

        guard handshakeSucceeded, movieSize > 0 else {
            throw ProofError("Proof finished with incomplete evidence")
        }
        if let hostPID, hostPID != launchedPID {
            throw ProofError("PID mismatch after handshake: simctl \(launchedPID) vs host \(hostPID)")
        }
    }

    private static func argumentValue(_ name: String) -> String? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }

    private static func bootSimulator() throws -> (udid: String, name: String, state: String) {
        let listing = try runProcess("/usr/bin/xcrun", ["simctl", "list", "devices", "available"])
        if let booted = firstDevice(in: listing, matching: { $0.state == "Booted" && $0.name.contains("iPhone") }) {
            return booted
        }
        guard let candidate = firstDevice(in: listing, matching: { $0.name.contains("iPhone") }) else {
            throw ProofError("No available iPhone simulator was found")
        }
        try runProcess("/usr/bin/xcrun", ["simctl", "boot", candidate.udid])
        try runProcess("/usr/bin/xcrun", ["simctl", "bootstatus", candidate.udid, "-b"])
        return (candidate.udid, candidate.name, "Booted")
    }

    private static func firstDevice(
        in listing: String,
        matching predicate: ((udid: String, name: String, state: String)) -> Bool
    ) -> (udid: String, name: String, state: String)? {
        let pattern = #"^\s+(.+) \(([0-9A-F-]{36})\) \((Booted|Shutdown|Shutting Down)\)"#
        let regex = try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
        let range = NSRange(listing.startIndex..<listing.endIndex, in: listing)
        for match in regex.matches(in: listing, range: range) {
            guard let nameRange = Range(match.range(at: 1), in: listing),
                  let udidRange = Range(match.range(at: 2), in: listing),
                  let stateRange = Range(match.range(at: 3), in: listing) else { continue }
            let device = (String(listing[udidRange]), String(listing[nameRange]), String(listing[stateRange]))
            let named = (udid: device.0, name: device.1, state: device.2)
            if predicate(named) { return named }
        }
        return nil
    }

    private static func parseLaunchPID(_ output: String) -> Int32? {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = trimmed.lastIndex(of: ":") else { return Int32(trimmed) }
        return Int32(trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces))
    }

    private static func parseHostPID(_ log: String) -> Int32? {
        for line in log.split(separator: "\n") {
            if line.hasPrefix("AppStageiOSTestHost pid: ") {
                return Int32(line.dropFirst("AppStageiOSTestHost pid: ".count))
            }
        }
        return nil
    }

    private static func waitForRecordingStart(_ pipe: Pipe) throws {
        let handle = pipe.fileHandleForReading
        let deadline = Date().addingTimeInterval(10)
        var collected = ""
        while Date() < deadline {
            let data = handle.availableData
            if !data.isEmpty, let chunk = String(data: data, encoding: .utf8) {
                collected += chunk
                if collected.contains("Recording started") { return }
            } else {
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        throw ProofError("simctl recordVideo did not start: \(collected)")
    }

    @discardableResult
    private static func runProcess(_ launchPath: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        // xcodebuild can exceed the capacity of both pipes before it exits.
        // Capture to disposable files so the child never waits for the parent
        // to drain its output, while preserving separate stdout and stderr.
        let captureDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: captureDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: captureDirectory) }
        let stdoutURL = captureDirectory.appendingPathComponent("stdout")
        let stderrURL = captureDirectory.appendingPathComponent("stderr")
        FileManager.default.createFile(atPath: stdoutURL.path, contents: nil)
        FileManager.default.createFile(atPath: stderrURL.path, contents: nil)
        let stdout = try FileHandle(forWritingTo: stdoutURL)
        let stderr = try FileHandle(forWritingTo: stderrURL)
        defer { try? stdout.close(); try? stderr.close() }
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        process.waitUntilExit()
        let output = String(data: try Data(contentsOf: stdoutURL), encoding: .utf8) ?? ""
        let error = String(data: try Data(contentsOf: stderrURL), encoding: .utf8) ?? ""
        if process.terminationStatus != 0 {
            throw ProofError("\(launchPath) \(arguments.joined(separator: " ")) failed (\(process.terminationStatus)): \(error)\(output)")
        }
        return output.isEmpty ? error : output
    }

    private static func log(_ message: String) {
        fputs("\(message)\n", stderr)
    }
}

private struct ProofError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
