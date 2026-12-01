import Darwin
import Foundation
import XCTest
@testable import HostsCore

private final class SessionFixture {
    let directory: URL
    let hosts: URL
    let configuration: HostSessionConfiguration
    let stopped = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var failure: Error?

    init(identity: HostSessionIdentity? = nil, timeout: TimeInterval = 4) throws {
        directory = URL(fileURLWithPath: "/private/tmp/MBHTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        hosts = directory.appendingPathComponent("hosts")
        try Data("127.0.0.1 localhost\n".utf8).write(to: hosts)
        configuration = HostSessionConfiguration(client: try identity ?? HostSessionIdentity.current())
        DispatchQueue.global().async { [self] in
            do {
                try HostSessionServer.run(directory: directory, configuration: configuration, startupTimeout: timeout) { request in
                    var result = try HostsCommitter(hostsURL: self.hosts, backupDirectory: self.directory.appendingPathComponent("backups")).apply(request)
                    result.dnsFlushed = true
                    return result
                }
            } catch {
                lock.lock()
                failure = error
                lock.unlock()
            }
            stopped.signal()
        }
    }

    func connect(nonce: String? = nil, serverUID: uid_t = geteuid()) throws -> HostSessionConnection {
        let deadline = Date().addingTimeInterval(2)
        var lastError: Error = HostSessionError.disconnected
        while Date() < deadline {
            lock.lock()
            let failure = failure
            lock.unlock()
            if let failure { throw failure }
            let socket = directory.appendingPathComponent("service/writer.sock")
            if FileManager.default.fileExists(atPath: socket.path) {
                do { return try HostSessionConnection.connect(to: socket, nonce: nonce ?? configuration.nonce, expectedServerUID: serverUID) }
                catch HostSessionError.disconnected { /* bind may precede listen */ }
            }
            Thread.sleep(forTimeInterval: 0.01)
            lastError = HostSessionError.disconnected
        }
        throw lastError
    }

    func finish(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(stopped.wait(timeout: .now() + 3), .success, "Helper must exit after disconnect or startup timeout", file: file, line: line)
        lock.lock()
        let failure = failure
        lock.unlock()
        XCTAssertNil(failure, "\(String(describing: failure))", file: file, line: line)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("service/writer.sock").path), file: file, line: line)
        try? FileManager.default.removeItem(at: directory)
    }
}

final class HostSessionTests: XCTestCase {
    func testOneAuthenticatedConnectionHandlesMultipleWritesAndConflicts() throws {
        let fixture = try SessionFixture()
        let connection = try fixture.connect()
        defer { connection.close(); fixture.finish() }
        let initial = try SafeFile.document(fixture.hosts)
        _ = try connection.apply(ApplyRequest(expectedDigest: initial.digest, change: .add(address: "10.0.0.1", hostnames: "app.test")))
        var document = try SafeFile.document(fixture.hosts)
        XCTAssertEqual(document.mappings.count, 2)
        XCTAssertThrowsError(try connection.apply(ApplyRequest(expectedDigest: initial.digest, change: .remove(id: 0)))) { error in
            guard case HostSessionError.remote = error else { return XCTFail("Expected an operation error: \(error)") }
        }
        let id = try XCTUnwrap(document.mappings.last?.id)
        _ = try connection.apply(ApplyRequest(expectedDigest: document.digest, change: .setEnabled(id: id, enabled: false)))
        document = try SafeFile.document(fixture.hosts)
        XCTAssertEqual(document.mappings.last?.isEnabled, false)
        _ = try connection.apply(ApplyRequest(expectedDigest: document.digest, change: .remove(id: id)))
        XCTAssertEqual(try SafeFile.document(fixture.hosts), initial)
    }

    func testWrongNonceIsRejectedAndCannotUseHelper() throws {
        let fixture = try SessionFixture()
        XCTAssertThrowsError(try fixture.connect(nonce: String(repeating: "x", count: 72)))
        let connection = try fixture.connect()
        connection.close()
        fixture.finish()
    }

    func testPIDReuseCannotInheritAnotherAuditToken() throws {
        let identity = try HostSessionIdentity.current()
        var token = identity.auditToken
        token[token.count - 1] ^= 1
        let altered = HostSessionIdentity(uid: identity.uid, pid: identity.pid, auditToken: token)
        let fixture = try SessionFixture(identity: altered, timeout: 0.5)
        XCTAssertThrowsError(try fixture.connect())
        fixture.finish()
    }

    func testClientRejectsUnexpectedServerUser() throws {
        let fixture = try SessionFixture(timeout: 0.5)
        XCTAssertThrowsError(try fixture.connect(serverUID: geteuid() + 1))
        fixture.finish()
    }

    func testServerRefusesSharedDirectoryAndPreexistingService() throws {
        let directory = URL(fileURLWithPath: "/private/tmp/MBHUnsafe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = HostSessionConfiguration(client: try HostSessionIdentity.current())
        XCTAssertThrowsError(try HostSessionServer.run(directory: directory, configuration: configuration) { _ in
            XCTFail("No request should be handled")
            return ApplyResult(backupPath: nil)
        })
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let existing = directory.appendingPathComponent("service")
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: false)
        let sentinel = existing.appendingPathComponent("do-not-remove")
        try Data("preserved".utf8).write(to: sentinel)
        XCTAssertThrowsError(try HostSessionServer.run(directory: directory, configuration: configuration) { _ in ApplyResult(backupPath: nil) })
        XCTAssertEqual(try String(contentsOf: sentinel), "preserved")
    }

    func testFrameLimitsAndEOF() throws {
        var descriptors: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors), 0)
        let sender = try HostSessionChannel(descriptor: descriptors[0])
        let receiver = try HostSessionChannel(descriptor: descriptors[1])
        XCTAssertThrowsError(try sender.send(String(repeating: "x", count: HostSessionChannel.maximumFrameSize)))
        var excessive = UInt32(HostSessionChannel.maximumFrameSize + 1).bigEndian
        _ = withUnsafeBytes(of: &excessive) { Darwin.write(sender.descriptor, $0.baseAddress!, $0.count) }
        XCTAssertThrowsError(try receiver.receive(HostSessionMessage.self))
        sender.close()
        XCTAssertNil(try receiver.receive(HostSessionMessage.self))
    }
}
