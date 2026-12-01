import Darwin
import Foundation
import XCTest
@testable import HostsCore

final class HostsCommitterTests: XCTestCase {
    private var directory: URL!
    private var hosts: URL!
    private var backups: URL!
    private let original = "# Keep this\n127.0.0.1 localhost\n# 10.0.0.1 app.test # note\n"

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("HostsCoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        hosts = directory.appendingPathComponent("hosts")
        backups = directory.appendingPathComponent("backups")
        try Data(original.utf8).write(to: hosts)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: hosts.path)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func request(_ change: HostChange, text: String? = nil) throws -> ApplyRequest {
        ApplyRequest(expectedDigest: try HostsDocument(text: text ?? original).digest, change: change)
    }

    private var writer: HostsCommitter { HostsCommitter(hostsURL: hosts, backupDirectory: backups) }

    func testApplyCreatesExactBackupAndPreservesMode() throws {
        let result = try writer.apply(request(.setEnabled(id: 2, enabled: true)))
        let backup = try XCTUnwrap(result.backupPath)
        XCTAssertEqual(try String(contentsOfFile: backup, encoding: .utf8), original)
        XCTAssertEqual(try String(contentsOf: hosts, encoding: .utf8), original.replacingOccurrences(of: "# 10.0.0.1", with: "10.0.0.1"))
        let attributes = try FileManager.default.attributesOfItem(atPath: hosts.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o640)
        let backupAttributes = try FileManager.default.attributesOfItem(atPath: backup)
        XCTAssertEqual((backupAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: directory.path).contains(where: { $0.hasPrefix(".menubar-hosts") }))
    }

    func testStaleRequestNeverOverwritesOtherChanges() throws {
        let external = original + "10.0.0.2 external.test\n"
        try Data(external.utf8).write(to: hosts)
        XCTAssertThrowsError(try writer.apply(request(.remove(id: 1)))) { error in
            guard case HostsError.staleFile = error else { return XCTFail("Expected staleFile, got \(error)") }
        }
        XCTAssertEqual(try String(contentsOf: hosts, encoding: .utf8), external)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: backups.path).contains(where: { $0.hasSuffix(".bak") }))
    }

    func testAddToggleAndDeletePersistAcrossReloads() throws {
        _ = try writer.apply(request(.add(address: "::1", hostnames: "v6.test alias.test")))
        var doc = try SafeFile.document(hosts)
        let id = try XCTUnwrap(doc.mappings.last?.id)
        _ = try writer.apply(ApplyRequest(expectedDigest: doc.digest, change: .setEnabled(id: id, enabled: false)))
        doc = try SafeFile.document(hosts)
        XCTAssertEqual(doc.mappings.last?.isEnabled, false)
        _ = try writer.apply(ApplyRequest(expectedDigest: doc.digest, change: .remove(id: id)))
        XCTAssertEqual(try SafeFile.document(hosts).text, original)
    }

    func testInvalidChangeDoesNotModifyHosts() throws {
        XCTAssertThrowsError(try writer.apply(request(.add(address: "bad", hostnames: "app.test"))))
        XCTAssertEqual(try String(contentsOf: hosts, encoding: .utf8), original)
        XCTAssertThrowsError(try writer.apply(request(.remove(id: 0))))
    }

    func testNoOpDoesNotCreateBackup() throws {
        let result = try writer.apply(request(.setEnabled(id: 1, enabled: true)))
        XCTAssertNil(result.backupPath)
        XCTAssertEqual(try String(contentsOf: hosts, encoding: .utf8), original)
    }

    func testRefusesSymlinkAsHosts() throws {
        let link = directory.appendingPathComponent("hosts-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: hosts)
        XCTAssertThrowsError(try SafeFile.read(link))
        let unsafe = HostsCommitter(hostsURL: link, backupDirectory: backups)
        XCTAssertThrowsError(try unsafe.apply(request(.remove(id: 1))))
        XCTAssertEqual(try String(contentsOf: hosts, encoding: .utf8), original)
    }

    func testRefusesSymlinkAsBackupDirectory() throws {
        let actual = directory.appendingPathComponent("actual")
        try FileManager.default.createDirectory(at: actual, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: backups, withDestinationURL: actual)
        XCTAssertThrowsError(try writer.apply(request(.remove(id: 1))))
        XCTAssertEqual(try String(contentsOf: hosts, encoding: .utf8), original)
    }

    func testRefusesInvalidUTF8AndSpecialFile() throws {
        try Data([0xFF, 0xFE]).write(to: hosts)
        XCTAssertThrowsError(try SafeFile.document(hosts))
        XCTAssertThrowsError(try SafeFile.read(directory))
        let fifo = directory.appendingPathComponent("fifo")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        XCTAssertThrowsError(try SafeFile.read(fifo))
    }
}
