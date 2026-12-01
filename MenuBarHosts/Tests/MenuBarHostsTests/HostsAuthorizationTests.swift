import Darwin
import Foundation
import XCTest
import HostsCore
@testable import MenuBarHosts

final class HostsAuthorizationTests: XCTestCase {
    func testManualAdministratorHandshakeWithoutChangingHosts() throws {
        guard ProcessInfo.processInfo.environment["MENUBAR_HOSTS_VERIFY_ROOT"] == "1" else {
            throw XCTSkip("Opt-in manual administrator authorization check")
        }
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let helper = package.appendingPathComponent("build/Hosts.app/Contents/Helpers/HostsWriter")
        let connection = try HostSessionLauncher.start(helper: helper)
        // Handshake only: do not send any hosts operation or flush system DNS.
        connection.close()
    }

    func testAppleScriptLauncherStartsRealSeparateHelperProcess() throws {
        // Walk from the test executable to SwiftPM's sibling product directory.
        var directory = Bundle(for: HostsAuthorizationTests.self).bundleURL
        var helper: URL?
        for _ in 0..<6 {
            let candidate = directory.appendingPathComponent("HostSessionFixture")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { helper = candidate; break }
            directory.deleteLastPathComponent()
        }
        if helper == nil {
            let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let candidate = package.appendingPathComponent(".build/debug/HostSessionFixture")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { helper = candidate }
        }
        let connection = try HostSessionLauncher.start(helper: XCTUnwrap(helper), expectedServerUID: geteuid(), administratorPrivileges: false)
        defer { connection.close() }
        for _ in 0..<3 {
            let result = try connection.apply(ApplyRequest(expectedDigest: "fixture", change: .remove(id: 0)))
            XCTAssertTrue(result.dnsFlushed)
        }
    }

    func testLauncherReportsActualExecFailureInsteadOfGenericTimeout() {
        XCTAssertThrowsError(try HostSessionLauncher.start(helper: URL(fileURLWithPath: "/nonexistent/HostsWriter"),
            expectedServerUID: geteuid(), administratorPrivileges: false)) { error in
                XCTAssertTrue(error.localizedDescription.contains("/nonexistent/HostsWriter"), error.localizedDescription)
        }
    }

    func testOnlyFirstWriteBootstrapsAuthorizationEvenAfterOperationError() throws {
        let directory = URL(fileURLWithPath: "/private/tmp/MBHAuthTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let hosts = directory.appendingPathComponent("hosts")
        try Data("127.0.0.1 localhost\n".utf8).write(to: hosts)
        let configuration = HostSessionConfiguration(client: try HostSessionIdentity.current())
        let stopped = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            defer { stopped.signal() }
            do {
                try HostSessionServer.run(directory: directory, configuration: configuration, startupTimeout: 3) { request in
                    try HostsCommitter(hostsURL: hosts, backupDirectory: directory.appendingPathComponent("backups")).apply(request)
                }
            } catch { XCTFail("Fixture helper failed: \(error)") }
        }
        var bootstraps = 0
        let session = HostsAuthorizationSession {
            bootstraps += 1
            let socket = directory.appendingPathComponent("service/writer.sock")
            let deadline = Date().addingTimeInterval(2)
            while Date() < deadline {
                if FileManager.default.fileExists(atPath: socket.path) {
                    do { return try HostSessionConnection.connect(to: socket, nonce: configuration.nonce, expectedServerUID: geteuid()) }
                    catch HostSessionError.disconnected { /* bind may precede listen */ }
                }
                Thread.sleep(forTimeInterval: 0.01)
            }
            throw HostSessionError.disconnected
        }
        defer {
            session.shutdown()
            XCTAssertEqual(stopped.wait(timeout: .now() + 3), .success)
            try? FileManager.default.removeItem(at: directory)
        }
        XCTAssertEqual(bootstraps, 0, "Launching the UI must not request authorization")
        let original = try SafeFile.document(hosts)
        _ = try session.apply(ApplyRequest(expectedDigest: original.digest, change: .add(address: "10.0.0.1", hostnames: "app.test")))
        XCTAssertThrowsError(try session.apply(ApplyRequest(expectedDigest: original.digest, change: .remove(id: 0))))
        let current = try SafeFile.document(hosts)
        XCTAssertThrowsError(try session.apply(ApplyRequest(expectedDigest: current.digest,
            change: .add(address: "10.0.0.2", hostnames: String(repeating: "long.test ", count: 3_000)))))
        _ = try session.apply(ApplyRequest(expectedDigest: current.digest, change: .setEnabled(id: 1, enabled: false)))
        XCTAssertEqual(bootstraps, 1, "Later writes and recoverable errors must reuse the same authorization")
        XCTAssertEqual(try SafeFile.document(hosts).mappings.last?.isEnabled, false)
    }

    func testCancelledAuthorizationCanBeRetriedWithoutCachingFailure() {
        var bootstraps = 0
        let session = HostsAuthorizationSession {
            bootstraps += 1
            throw AuthorizationCancelled()
        }
        let request = ApplyRequest(expectedDigest: "unused", change: .remove(id: 0))
        XCTAssertThrowsError(try session.apply(request))
        XCTAssertThrowsError(try session.apply(request))
        XCTAssertEqual(bootstraps, 2)
        session.shutdown()
    }
}
