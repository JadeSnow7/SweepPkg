import Foundation
@testable import SweepPkgCore
import XCTest

final class EnvironmentRegistryTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    private func executable(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    func testStoreLocationAndEmptyReads() throws {
        let home = try temporaryDirectory()
        let xdg = home.appendingPathComponent("config")
        let file = home.appendingPathComponent("override")
        var env = ["XDG_CONFIG_HOME": xdg.path]
        XCTAssertEqual(EnvironmentRegistryStore(environment: [:], homeDir: home).fileURL.path, home.path + "/.config/sweep-pkg/registry.json")
        XCTAssertEqual(EnvironmentRegistryStore(environment: env, homeDir: home).fileURL.path, xdg.path + "/sweep-pkg/registry.json")
        env["SWEEP_PKG_REGISTRY_PATH"] = file.path
        XCTAssertEqual(EnvironmentRegistryStore(environment: env).fileURL.path, file.path)
        let store = EnvironmentRegistryStore(environment: env, fileURL: xdg)
        XCTAssertEqual(store.fileURL, xdg)
        XCTAssertTrue(try store.load().entries.isEmpty)
        XCTAssertTrue(try store.prune().dryRun)
        XCTAssertFalse(FileManager.default.fileExists(atPath: xdg.path))
    }

    func testDetectionStableIdentityAndAtomicReplacement() throws {
        let dir = try temporaryDirectory()
        let store = EnvironmentRegistryStore(fileURL: dir.appendingPathComponent("cfg/registry.json"))
        let python = dir.appendingPathComponent("project/.venv")
        let node = dir.appendingPathComponent("node/bin/npm")
        try executable(python.appendingPathComponent("bin/python3"))
        try Data().write(to: python.appendingPathComponent("pyvenv.cfg"))
        try executable(node)
        _ = try store.add(path: dir.path, kind: .workspace)
        let old = try FileHandle(forReadingFrom: store.fileURL)
        defer { try? old.close() }
        _ = try store.add(path: node.deletingLastPathComponent().deletingLastPathComponent().path)
        let entry = try XCTUnwrap(store.add(path: dir.path + "/project/../project/").affectedEntries.first?.entry)
        XCTAssertEqual(entry.kind, .python)
        XCTAssertEqual(entry.label, "project/.venv")
        XCTAssertEqual(entry.path, python.path)
        XCTAssertEqual(entry.id, "env:" + SHA256Hasher.hexPrefix("python:" + python.path, byteCount: 4))
        XCTAssertEqual(try store.add(path: python.appendingPathComponent("bin/python3").path).status, "unchanged")
        let updated = try store.add(path: python.path, label: "My project")
        XCTAssertEqual(updated.status, "updated")
        XCTAssertEqual(updated.affectedEntries.first?.entry.addedAt, entry.addedAt)
        XCTAssertEqual(try store.add(path: python.path).affectedEntries.first?.entry.label, "My project")
        XCTAssertEqual(try store.load().entries.map(\.kind), [.python, .node, .workspace])
        let original = try JSONDecoder().decode(EnvironmentRegistryDocument.self, from: XCTUnwrap(try old.readToEnd()))
        XCTAssertEqual(original.entries.map(\.kind), [.workspace])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.fileURL.deletingLastPathComponent().path), ["registry.json"])
        XCTAssertEqual(try store.remove(entry.id).status, "removed")
        XCTAssertEqual(try store.add(path: node.path).affectedEntries.first?.entry.kind, .node)
        let standalone = dir.appendingPathComponent("python3.13")
        try executable(standalone)
        XCTAssertEqual(try store.add(path: standalone.path).affectedEntries.first?.entry.path, standalone.path)
        XCTAssertThrowsError(try store.add(path: standalone.path, kind: .workspace))
    }

    func testInvalidEntriesAndPrune() throws {
        let dir = try temporaryDirectory()
        let project = dir.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let store = EnvironmentRegistryStore(fileURL: dir.appendingPathComponent("registry.json"))
        _ = try store.add(path: project.path)
        try Data().write(to: project.appendingPathComponent("pyvenv.cfg"))
        XCTAssertThrowsError(try store.add(path: project.path, kind: .python))
        XCTAssertEqual(try store.add(path: project.path).affectedEntries.first?.entry.kind, .python)
        XCTAssertNil(try store.list().summary.invalidCount)
        XCTAssertEqual(try store.list(check: true).entries.first?.reason, "Executable bin/python3 not found")
        let bytes = try Data(contentsOf: store.fileURL)
        XCTAssertEqual(try store.prune().affectedEntries.map(\.entry.kind), [.python])
        XCTAssertEqual(try Data(contentsOf: store.fileURL), bytes)
        XCTAssertEqual(try store.prune(apply: true).totalEntries, 1)
        try FileManager.default.removeItem(at: project)
        XCTAssertEqual(try store.list(check: true).entries.first?.reason, "Path does not exist")
        XCTAssertEqual(try store.remove(project.path + "/./").totalEntries, 0)
    }

    func testDamagedAndFutureDocumentsArePreserved() throws {
        let dir = try temporaryDirectory()
        let store = EnvironmentRegistryStore(fileURL: dir.appendingPathComponent("registry.json"))
        for payload in ["{", #"{"schemaVersion":3}"#] {
            let data = Data(payload.utf8)
            try data.write(to: store.fileURL)
            XCTAssertThrowsError(try store.add(path: dir.path)) { error in
                switch (payload, error as? RegistryError) {
                case ("{", .invalidDocument), (_, .unsupportedVersion(_, 3)): break
                default: XCTFail("Unexpected error: \(error)")
                }
            }
            XCTAssertEqual(try Data(contentsOf: store.fileURL), data)
        }
        XCTAssertThrowsError(try EnvironmentRegistryStore(fileURL: dir).load())
    }
}
