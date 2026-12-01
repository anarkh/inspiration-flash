import Foundation
import XCTest
import HostsCore
@testable import MenuBarHosts

@MainActor
final class HostsStoreTests: XCTestCase {
    private func fixture() throws -> (directory: URL, hosts: URL, configuration: URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("HostsStoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let hosts = directory.appendingPathComponent("hosts")
        try Data("127.0.0.1 localhost\n10.0.0.1 app.test api.test # staging\n".utf8).write(to: hosts)
        return (directory, hosts, directory.appendingPathComponent("config/mappings.json"))
    }

    private func store(hosts: URL, configuration: URL, directory: URL) -> HostsStore {
        HostsStore(hostsURL: hosts, configurationURL: configuration) { request in
            var result = try HostsCommitter(hostsURL: hosts, backupDirectory: directory.appendingPathComponent("backups")).apply(request)
            result.dnsFlushed = true
            return result
        }
    }

    func testDisabledMappingSurvivesPollingCommentRemovalRestartAndReenable() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = store(hosts: fixture.hosts, configuration: fixture.configuration, directory: fixture.directory)
        store.reload()
        let mapping = try XCTUnwrap(store.mappings.last)
        let disabled = await store.setEnabled(false, mapping: mapping)
        XCTAssertTrue(disabled)
        XCTAssertEqual(store.mappings.count, 2)
        XCTAssertEqual(store.mappings.last?.id, mapping.id)
        XCTAssertEqual(store.mappings.last?.isEnabled, false)
        for _ in 0..<4 { store.reload(clearMessage: false) }
        XCTAssertEqual(store.mappings.count, 2)

        // Reproduce the old loss: another hosts writer drops inactive comment lines.
        try Data("127.0.0.1 localhost\n".utf8).write(to: fixture.hosts)
        for _ in 0..<4 { store.reload(clearMessage: false) }
        XCTAssertEqual(store.mappings.count, 2)
        XCTAssertEqual(store.mappings.last?.id, mapping.id)
        XCTAssertEqual(store.mappings.last?.isEnabled, false)

        let restarted = self.store(hosts: fixture.hosts, configuration: fixture.configuration, directory: fixture.directory)
        restarted.reload()
        XCTAssertEqual(restarted.mappings.last?.id, mapping.id)
        XCTAssertEqual(restarted.mappings.last?.isEnabled, false)
        let enabled = await restarted.setEnabled(true, mapping: mapping)
        XCTAssertTrue(enabled)
        XCTAssertEqual(restarted.mappings.count, 2)
        XCTAssertEqual(restarted.mappings.last?.isEnabled, true)
        XCTAssertEqual(try SafeFile.document(fixture.hosts).mappings.last?.comment, "staging")

        let deleted = await restarted.remove(mapping)
        XCTAssertTrue(deleted)
        restarted.reload()
        XCTAssertEqual(restarted.mappings.count, 1)
        let afterDelete = self.store(hosts: fixture.hosts, configuration: fixture.configuration, directory: fixture.directory)
        afterDelete.reload()
        XCTAssertEqual(afterDelete.mappings.count, 1)
    }

    func testDeleteMissingDisabledMappingOnlyRemovesLocalEntry() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = store(hosts: fixture.hosts, configuration: fixture.configuration, directory: fixture.directory)
        store.reload()
        let mapping = try XCTUnwrap(store.mappings.last)
        try Data("127.0.0.1 localhost\n".utf8).write(to: fixture.hosts)
        store.reload()
        let removed = await store.remove(mapping)
        XCTAssertTrue(removed)
        XCTAssertEqual(store.mappings.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.directory.appendingPathComponent("backups").path))
        XCTAssertEqual(try MappingRegistry.load(from: fixture.configuration).entries.count, 1)
    }

    func testAuthorizationCancellationDoesNotChangeSavedCheckboxOrDeleteEntry() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = HostsStore(hostsURL: fixture.hosts, configurationURL: fixture.configuration) { _ in
            throw AuthorizationCancelled()
        }
        store.reload()
        let mapping = try XCTUnwrap(store.mappings.last)
        let disabled = await store.setEnabled(false, mapping: mapping)
        XCTAssertFalse(disabled)
        XCTAssertEqual(store.mappings.last?.isEnabled, true)
        let removed = await store.remove(mapping)
        XCTAssertFalse(removed)
        store.reload()
        XCTAssertEqual(store.mappings.count, 2)
        XCTAssertEqual(try MappingRegistry.load(from: fixture.configuration).entries.count, 2)
    }

    func testLineChangesDoNotToggleAnotherSavedMapping() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = store(hosts: fixture.hosts, configuration: fixture.configuration, directory: fixture.directory)
        store.reload()
        let mapping = try XCTUnwrap(store.mappings.last)
        try Data("# inserted\n10.0.0.2 other.test\n127.0.0.1 localhost\n10.0.0.1 app.test api.test # staging\n".utf8).write(to: fixture.hosts)
        store.reload()
        let disabled = await store.setEnabled(false, mapping: mapping)
        XCTAssertTrue(disabled)
        let document = try SafeFile.document(fixture.hosts)
        XCTAssertEqual(document.mappings.first?.hostnames, ["other.test"])
        XCTAssertEqual(document.mappings.first?.isEnabled, true)
        XCTAssertEqual(document.mappings.last?.hostnames, ["app.test", "api.test"])
        XCTAssertEqual(document.mappings.last?.isEnabled, false)
    }
}
