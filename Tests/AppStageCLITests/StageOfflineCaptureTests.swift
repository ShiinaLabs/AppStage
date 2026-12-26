import Foundation
import Darwin
import XCTest
@testable import AppStageCLI

final class StageOfflineCaptureTests: XCTestCase {
    func testValidHostContractAndRejectsEscapingOutputAndDuplicateCase() throws {
        func catalog(_ names: [String]) -> OfflineCatalog {
            .init(schemaVersion: 1, host: "example", cases: [.init(id: "case", executable: "run.sh", arguments: [], frameRate: 30, timeoutSeconds: 10, artifacts: names.map { .init(name: $0, kind: "metadata", width: nil, height: nil, frameCount: nil) })])
        }
        XCTAssertNoThrow(try catalog(["metadata.json"]).validate())
        XCTAssertThrowsError(try catalog(["../outside.json"]).validate())
        XCTAssertThrowsError(try catalog(["manifest.json"]).validate())
        XCTAssertThrowsError(try catalog(["metadata.json", "metadata.json"]).validate())
        let good = catalog(["metadata.json"])
        XCTAssertThrowsError(try OfflineCatalog(schemaVersion: 1, host: "example", cases: good.cases + good.cases).validate())
    }
    func testTimeoutKillsHostThatIgnoresTERMAndWritesFailedManifest() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let executable = folder.appendingPathComponent("run.sh")
        try Data("#!/bin/sh\ntrap '' TERM\nprintf '%s' $$ > \"$1/pid.txt\"\nwhile :; do :; done\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let catalog = OfflineCatalog(schemaVersion: 1, host: "example", cases: [.init(id: "case", executable: "run.sh", arguments: [], frameRate: 30, timeoutSeconds: 1, artifacts: [.init(name: "metadata.json", kind: "metadata", width: nil, height: nil, frameCount: nil)])])
        let file = folder.appendingPathComponent("catalog.json")
        try JSONEncoder().encode(catalog).write(to: file)
        let output = folder.appendingPathComponent("output")
        let command = try CaptureOfflineCommand.parse(["--catalog",file.path,"--case-id","case","--output-dir",output.path])
        let clock = ContinuousClock()
        let start = clock.now
        do { try await command.run(); XCTFail("Unresponsive producer must fail") } catch {
            XCTAssertTrue(String(describing: error).contains("timed out"))
        }
        XCTAssertLessThan(clock.now-start, .seconds(4))
        let report = try JSONSerialization.jsonObject(with: Data(contentsOf:output.appendingPathComponent("manifest.json"))) as? [String: Any]
        XCTAssertEqual(report?["status"] as? String,"failed")
        XCTAssertTrue((report?["error"] as? String)?.contains("timed out") == true)
        let pid = try String(contentsOf:output.appendingPathComponent("pid.txt"),encoding:.utf8)
        XCTAssertEqual(kill(try XCTUnwrap(Int32(pid)),0),-1)
    }
    func testMetadataHashAndRejectsInvalidObject() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("metadata.json")
        try Data(#"{"seed":3187}"#.utf8).write(to: file)
        let spec = OfflineCatalog.Expected(name: "metadata.json", kind: "metadata", width: nil, height: nil, frameCount: nil)
        let result = try await OfflineArtifact.validate(spec, directory: folder, frameRate: 30)
        XCTAssertEqual(result.sha256.count, 64)
        XCTAssertEqual(result.bytes, 13)
        try Data("[]".utf8).write(to: file)
        do { _ = try await OfflineArtifact.validate(spec, directory: folder, frameRate: 30); XCTFail("Array is not metadata object") } catch { }
    }
}
