import Foundation
import XCTest
@testable import HostsCore

final class MappingRegistryTests: XCTestCase {
    func testOnlyExplicitRemoveDropsSavedEntries() throws {
        var registry = MappingRegistry()
        registry.reconcile(with: try HostsDocument(text: "10.0.0.1 app.test\n::1 v6.test\n"))
        let ids = registry.entries.map(\.id)
        registry.reconcile(with: try HostsDocument(text: "# 10.0.0.1 app.test\n"))
        XCTAssertEqual(registry.entries.map(\.id), ids)
        XCTAssertEqual(registry.entries.map(\.isEnabled), [false, false])
        registry.reconcile(with: try HostsDocument(text: ""))
        XCTAssertEqual(registry.entries.map(\.id), ids)
        registry.remove(id: ids[0])
        registry.reconcile(with: try HostsDocument(text: ""))
        XCTAssertEqual(registry.entries.map(\.id), [ids[1]])
    }

    func testCanonicalAddressesAndNamesDoNotCreateDuplicateRows() throws {
        var registry = MappingRegistry()
        registry.reconcile(with: try HostsDocument(text: "# 2001:db8::1 App.TEST\n"))
        let id = try XCTUnwrap(registry.entries.first?.id)
        registry.reconcile(with: try HostsDocument(text: "2001:0db8:0:0:0:0:0:1 app.test.\n"))
        XCTAssertEqual(registry.entries.count, 1)
        XCTAssertEqual(registry.entries.first?.id, id)
        XCTAssertEqual(registry.entries.first?.isEnabled, true)
    }

    func testDuplicateLinesResolveToTheirOwnCurrentIndices() throws {
        var registry = MappingRegistry()
        let document = try HostsDocument(text: "# header\n10.0.0.1 app.test # first\n# 10.0.0.1 app.test # second\n")
        registry.reconcile(with: document)
        XCTAssertEqual(registry.entries.count, 2)
        XCTAssertEqual(registry.mapping(id: registry.entries[0].id, in: document)?.id, 1)
        XCTAssertEqual(registry.mapping(id: registry.entries[1].id, in: document)?.id, 2)
        XCTAssertEqual(registry.entries.map(\.isEnabled), [true, false])
    }

    func testSavedListRoundTripsDisabledEntriesAndPrivatePermissions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MappingRegistryTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config/mappings.json")
        var registry = MappingRegistry()
        registry.reconcile(with: try HostsDocument(text: "# 10.0.0.1 app.test # retained\n"))
        try registry.save(to: url)
        XCTAssertEqual(try MappingRegistry.load(from: url), registry)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        registry.reconcile(with: try HostsDocument(text: ""))
        XCTAssertEqual(registry.entries.first?.comment, "retained")
    }

    func testRestoreCommentCannotInsertAnotherHostsLine() throws {
        let document = try HostsDocument(text: "")
        XCTAssertThrowsError(try document.adding(address: "10.0.0.1", hostnames: "app.test", comment: "note\n10.0.0.2 injected.test"))
        XCTAssertThrowsError(try document.adding(address: "10.0.0.1", hostnames: "app.test", comment: "note\0"))
    }
}
