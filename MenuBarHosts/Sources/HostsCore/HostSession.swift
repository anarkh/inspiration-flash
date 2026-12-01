import Darwin
import Foundation

public enum HostSessionError: LocalizedError {
    case disconnected
    case invalidMessage
    case unauthorized
    case remote(String)

    public var errorDescription: String? {
        switch self {
        case .disconnected: return "授权写入助手已断开，请重试以重新授权。"
        case .invalidMessage: return "授权写入助手返回了无效消息。"
        case .unauthorized: return "授权写入助手拒绝了连接。"
        case .remote(let message): return message
        }
    }
}

/// Full kernel audit tokens include the PID version, so PID reuse cannot inherit a session.
public struct HostSessionIdentity: Codable, Equatable, Sendable {
    public let uid: uid_t
    public let pid: pid_t
    public let auditToken: Data

    public init(uid: uid_t, pid: pid_t, auditToken: Data) {
        self.uid = uid
        self.pid = pid
        self.auditToken = auditToken
    }

    public static func current() throws -> Self {
        var token = audit_token_t()
        var count = mach_msg_type_number_t(MemoryLayout<audit_token_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &token) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { throw HostSessionError.unauthorized }
        return Self(uid: geteuid(), pid: getpid(), auditToken: withUnsafeBytes(of: token) { Data($0) })
    }

    public static func peer(of fd: Int32) throws -> Self {
        var uid: uid_t = 0
        var gid: gid_t = 0
        var pid: pid_t = 0
        var token = audit_token_t()
        var pidSize = socklen_t(MemoryLayout<pid_t>.size)
        var tokenSize = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getpeereid(fd, &uid, &gid) == 0,
              getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &pidSize) == 0,
              getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &tokenSize) == 0,
              tokenSize == MemoryLayout<audit_token_t>.size else { throw HostSessionError.unauthorized }
        return Self(uid: uid, pid: pid, auditToken: withUnsafeBytes(of: token) { Data($0) })
    }
}

public struct HostSessionConfiguration: Codable, Sendable {
    public let client: HostSessionIdentity
    public let nonce: String

    public init(client: HostSessionIdentity, nonce: String = UUID().uuidString + UUID().uuidString) {
        self.client = client
        self.nonce = nonce
    }

    public func validate() throws {
        guard client.pid > 0, client.auditToken.count == MemoryLayout<audit_token_t>.size,
              (32...256).contains(nonce.utf8.count) else { throw HostSessionError.unauthorized }
    }
}

enum HostSessionMessage: Codable {
    case hello(nonce: String)
    case apply(ApplyRequest)
}

struct HostSessionReply: Codable {
    var ready = false
    var result: ApplyResult?
    var error: String?
}

/// A bounded length-prefixed JSON stream. No shell commands or arbitrary paths are accepted.
final class HostSessionChannel {
    static let maximumFrameSize = 65_536
    private(set) var descriptor: Int32

    init(descriptor: Int32) throws {
        self.descriptor = descriptor
        var enabled: Int32 = 1
        guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0,
              setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            Darwin.close(descriptor)
            self.descriptor = -1
            throw systemError("无法配置授权连接")
        }
    }

    func setTimeout(seconds: Int) throws {
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        guard setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0,
              setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0 else {
            throw systemError("无法设置授权连接超时")
        }
    }

    func send<T: Encodable>(_ message: T) throws {
        let data = try JSONEncoder().encode(message)
        guard !data.isEmpty, data.count <= Self.maximumFrameSize else { throw HostSessionError.invalidMessage }
        var length = UInt32(data.count).bigEndian
        try withUnsafeBytes(of: &length) { try writeAll($0) }
        try data.withUnsafeBytes { try writeAll($0) }
    }

    func receive<T: Decodable>(_ type: T.Type) throws -> T? {
        guard let header = try readExactly(4, allowEOF: true) else { return nil }
        let length = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard length > 0, length <= Self.maximumFrameSize,
              let data = try readExactly(Int(length)) else { throw HostSessionError.invalidMessage }
        return try JSONDecoder().decode(type, from: data)
    }

    private func writeAll(_ buffer: UnsafeRawBufferPointer) throws {
        var offset = 0
        while offset < buffer.count {
            let count = Darwin.write(descriptor, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw HostSessionError.disconnected }
            offset += count
        }
    }

    private func readExactly(_ length: Int, allowEOF: Bool = false) throws -> Data? {
        var data = Data(count: length)
        let total = try data.withUnsafeMutableBytes { buffer -> Int in
            var offset = 0
            while offset < length {
                let count = Darwin.read(descriptor, buffer.baseAddress!.advanced(by: offset), length - offset)
                if count < 0 && errno == EINTR { continue }
                if count == 0 && offset == 0 && allowEOF { return 0 }
                guard count > 0 else { throw HostSessionError.disconnected }
                offset += count
            }
            return offset
        }
        return total == 0 ? nil : data
    }

    func close() {
        if descriptor >= 0 {
            Darwin.shutdown(descriptor, SHUT_RDWR)
            Darwin.close(descriptor)
            descriptor = -1
        }
    }

    deinit { close() }
}

func sessionSocketAddress(_ path: String) throws -> sockaddr_un {
    var address = sockaddr_un()
    let bytes = Array(path.utf8CString)
    guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
        throw HostsError.io("授权连接路径过长。")
    }
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
        for index in bytes.indices { buffer[index] = UInt8(bitPattern: bytes[index]) }
    }
    return address
}

public final class HostSessionConnection {
    private let channel: HostSessionChannel
    private let cleanupDirectory: URL?
    private let onClose: (() -> Void)?
    private var didCleanup = false

    private init(channel: HostSessionChannel, cleanupDirectory: URL?, onClose: (() -> Void)?) {
        self.channel = channel
        self.cleanupDirectory = cleanupDirectory
        self.onClose = onClose
    }

    public static func connect(to socketURL: URL, nonce: String, expectedServerUID: uid_t = 0,
                               cleanupDirectory: URL? = nil, onClose: (() -> Void)? = nil) throws -> HostSessionConnection {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw systemError("无法建立授权连接") }
        let channel = try HostSessionChannel(descriptor: descriptor)
        try channel.setTimeout(seconds: 15)
        var address = try sessionSocketAddress(socketURL.path)
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw HostSessionError.disconnected }
        guard try HostSessionIdentity.peer(of: descriptor).uid == expectedServerUID else {
            throw HostSessionError.unauthorized
        }
        try channel.send(HostSessionMessage.hello(nonce: nonce))
        guard let reply = try channel.receive(HostSessionReply.self), reply.ready else {
            throw HostSessionError.unauthorized
        }
        return HostSessionConnection(channel: channel, cleanupDirectory: cleanupDirectory, onClose: onClose)
    }

    public func apply(_ request: ApplyRequest) throws -> ApplyResult {
        guard try JSONEncoder().encode(request).count <= 16_384 else {
            throw HostsError.io("一次添加的域名过多，请分几次添加。")
        }
        try channel.send(HostSessionMessage.apply(request))
        guard let reply = try channel.receive(HostSessionReply.self) else { throw HostSessionError.disconnected }
        if let error = reply.error { throw HostSessionError.remote(error) }
        guard let result = reply.result else { throw HostSessionError.invalidMessage }
        return result
    }

    public func close() {
        channel.close()
        guard !didCleanup else { return }
        didCleanup = true
        onClose?()
        if let cleanupDirectory {
            // The root helper removes its own protected socket directory on EOF.
            for _ in 0..<20 {
                if (try? FileManager.default.removeItem(at: cleanupDirectory)) != nil { break }
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
    }

    deinit { close() }
}
