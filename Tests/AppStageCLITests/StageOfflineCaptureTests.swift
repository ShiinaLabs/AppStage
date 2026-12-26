import Foundation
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
