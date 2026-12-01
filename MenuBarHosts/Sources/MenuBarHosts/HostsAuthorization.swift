import Darwin
import Foundation
import HostsCore

struct AuthorizationCancelled: Error {}

/// One root helper per UI lifetime. Only bootstrap requires administrator approval.
final class HostsAuthorizationSession: @unchecked Sendable {
    private let lock = NSLock()
    private let connect: () throws -> HostSessionConnection
    private var connection: HostSessionConnection?

    init(connect: @escaping () throws -> HostSessionConnection) { self.connect = connect }

    func apply(_ request: ApplyRequest) throws -> ApplyResult {
        lock.lock()
        defer { lock.unlock() }
        if connection == nil { connection = try connect() }
        do {
            return try connection!.apply(request)
        } catch HostSessionError.remote(let message) {
            // Validation/conflict errors do not discard the existing authorization.
            throw HostsError.io(message)
        } catch let error as HostsError {
            // Local input limits are not a failed authorization/transport either.
            throw error
        } catch {
            connection?.close()
            connection = nil
            // Do not replay a request whose write result is unknown. The UI reloads
            // hosts; a later explicit action can authorize a fresh session.
            throw error
        }
    }

    func shutdown() {
        lock.lock()
        defer { lock.unlock() }
        connection?.close()
        connection = nil
    }

    deinit { shutdown() }
}

enum HostsAuthorization {
    private static let session = HostsAuthorizationSession(connect: bootstrap)

    static func apply(_ request: ApplyRequest) throws -> ApplyResult { try session.apply(request) }
    static func shutdown() { session.shutdown() }

    private static func bootstrap() throws -> HostSessionConnection {
        guard let executable = Bundle.main.executableURL else { throw HostsError.io("无法定位应用程序。") }
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/HostsWriter")
        let development = executable.deletingLastPathComponent().appendingPathComponent("HostsWriter")
        let helper = FileManager.default.isExecutableFile(atPath: bundled.path) ? bundled : development
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            throw HostsError.io("缺少写入工具，请运行 build_app.sh 重新构建应用。")
        }
        return try HostSessionLauncher.start(helper: helper)
    }
}

enum HostSessionLauncher {
    static func start(helper: URL, expectedServerUID: uid_t = 0, administratorPrivileges: Bool = true) throws -> HostSessionConnection {
        // Short absolute path for UNIX sockets; private to the user and unpredictable.
        let directory = URL(fileURLWithPath: "/private/tmp/MBHosts-\(geteuid())-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        var connected = false
        let configuration = HostSessionConfiguration(client: try HostSessionIdentity.current())
        let configurationData = try JSONEncoder().encode(configuration).base64EncodedString()
        // Only this launch is authorized. Subsequent writes use the authenticated
        // local connection; no password, sudo rule, login item or daemon is installed.
        // Keep the authorized command attached to osascript for the entire session.
        // Detaching through nohup hides early exec/permission errors and can lose
        // the authorized process when its launcher exits.
        let command = "exec " + ShellQuoting.argument(helper.path) + " --serve " +
            ShellQuoting.argument(directory.path) + " " + ShellQuoting.argument(configurationData)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "do shell script " + ShellQuoting.appleScriptString(command) +
            (administratorPrivileges ? " with administrator privileges" : "")]
        let errors = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        try process.run()
        defer {
            if !connected {
                if process.isRunning { process.terminate() }
                try? FileManager.default.removeItem(at: directory)
            }
        }
        let socketURL = directory.appendingPathComponent("service/writer.sock")
        var connectionDeadline: Date?
        var lastError: Error = HostSessionError.disconnected
        while process.isRunning {
            if FileManager.default.fileExists(atPath: socketURL.path) {
                if connectionDeadline == nil { connectionDeadline = Date().addingTimeInterval(10) }
                do {
                    let connection = try HostSessionConnection.connect(to: socketURL, nonce: configuration.nonce,
                        expectedServerUID: expectedServerUID, cleanupDirectory: directory) {
                            // Retain the launcher until socket EOF has ended the helper.
                            let deadline = Date().addingTimeInterval(2)
                            while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
                            if process.isRunning { process.terminate() }
                        }
                    connected = true
                    return connection
                } catch HostSessionError.unauthorized { throw HostSessionError.unauthorized }
                catch { lastError = error }
            }
            if let connectionDeadline, Date() >= connectionDeadline {
                throw HostsError.io("授权助手连接失败：\(lastError.localizedDescription)")
            }
            // No deadline while the user is entering their administrator credentials.
            Thread.sleep(forTimeInterval: 0.05)
        }
        process.waitUntilExit()
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if message.contains("(-128)") { throw AuthorizationCancelled() }
        throw HostsError.io(message.isEmpty ? "授权写入助手提前退出（退出码 \(process.terminationStatus)）。" : message)
    }
}
