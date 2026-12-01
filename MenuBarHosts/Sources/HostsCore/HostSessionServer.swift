import Darwin
import Foundation

public enum HostSessionServer {
    private static let bindingLock = NSLock()

    public static func run(directory: URL, configuration: HostSessionConfiguration, startupTimeout: TimeInterval = 20,
                           handle: (ApplyRequest) throws -> ApplyResult) throws {
        try configuration.validate()
        let parent = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw systemError("无法读取授权会话目录") }
        defer { Darwin.close(parent) }
        var info = stat()
        guard fstat(parent, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_uid == configuration.client.uid, info.st_mode & 0o077 == 0 else {
            throw HostSessionError.unauthorized
        }

        // Keep the socket in a helper-owned subdirectory. The UI may rename its
        // parent, but cannot replace the socket or race privileged chmod/chown.
        guard mkdirat(parent, "service", 0o711) == 0 else { throw systemError("无法创建授权会话") }
        defer { unlinkat(parent, "service", AT_REMOVEDIR) }
        let child = openat(parent, "service", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard child >= 0 else { throw systemError("无法打开授权会话") }
        defer { Darwin.close(child) }
        var childInfo = stat()
        guard fstat(child, &childInfo) == 0, childInfo.st_uid == geteuid(), childInfo.st_mode & 0o022 == 0 else {
            throw HostSessionError.unauthorized
        }
        guard fchmod(child, 0o711) == 0 else { throw systemError("无法设置授权会话权限") }
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { throw systemError("无法创建授权监听器") }
        defer { Darwin.close(listener) }
        guard fcntl(listener, F_SETFD, FD_CLOEXEC) == 0 else { throw systemError("无法配置授权监听器") }
        try bind(listener, in: child)
        defer { unlinkat(child, "writer.sock", 0) }
        if geteuid() == 0 {
            guard fchownat(child, "writer.sock", configuration.client.uid, gid_t.max, AT_SYMLINK_NOFOLLOW) == 0 else {
                throw systemError("无法设置授权连接用户")
            }
        }
        guard fchmodat(child, "writer.sock", 0o600, AT_SYMLINK_NOFOLLOW) == 0,
              Darwin.listen(listener, 4) == 0 else { throw systemError("无法启动授权监听器") }

        let deadline = Date().addingTimeInterval(startupTimeout)
        while Date() < deadline {
            if kill(configuration.client.pid, 0) != 0 && errno == ESRCH { return }
            var event = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            let ready = poll(&event, 1, 100)
            if ready < 0 && errno == EINTR { continue }
            guard ready >= 0 else { throw systemError("授权监听失败") }
            if ready == 0 { continue }
            let descriptor = Darwin.accept(listener, nil, nil)
            guard descriptor >= 0 else { continue }
            let channel = try HostSessionChannel(descriptor: descriptor)
            var authenticated = false
            do {
                guard try HostSessionIdentity.peer(of: descriptor) == configuration.client else {
                    channel.close()
                    continue
                }
                try channel.setTimeout(seconds: 3)
                guard case let .hello(nonce)? = try channel.receive(HostSessionMessage.self), nonce == configuration.nonce else {
                    try? channel.send(HostSessionReply(error: "授权会话不匹配。"))
                    channel.close()
                    continue
                }
                try channel.send(HostSessionReply(ready: true))
                authenticated = true
                // Keep this one authenticated connection until the UI exits. A
                // kernel-closed descriptor ends the helper even after a forced quit.
                try channel.setTimeout(seconds: 0)
                try serve(channel, handle: handle)
                return
            } catch {
                channel.close()
                // A valid client disconnect is the end of the session, not a new
                // opportunity for another process to inherit root authorization.
                if authenticated { return }
            }
        }
    }

    private static func bind(_ listener: Int32, in directory: Int32) throws {
        // bindat is unavailable on macOS. Bind relative to the already-verified
        // directory descriptor, never through a user-replaceable pathname. The
        // standalone helper is single-threaded; serialize this short cwd change
        // as well so in-process fixture servers can be tested safely.
        bindingLock.lock()
        defer { bindingLock.unlock() }
        let previous = Darwin.open(".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard previous >= 0 else { throw systemError("无法读取当前目录") }
        defer { Darwin.close(previous) }
        guard fchdir(directory) == 0 else { throw systemError("无法进入授权会话目录") }
        defer { _ = fchdir(previous) }
        var address = try sessionSocketAddress("writer.sock")
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else { throw systemError("无法绑定授权监听器") }
    }

    private static func serve(_ channel: HostSessionChannel, handle: (ApplyRequest) throws -> ApplyResult) throws {
        while let message = try channel.receive(HostSessionMessage.self) {
            guard case let .apply(request) = message else { throw HostSessionError.invalidMessage }
            let reply: HostSessionReply
            do {
                guard try JSONEncoder().encode(request).count <= 16_384 else { throw HostsError.tooLarge }
                reply = HostSessionReply(result: try handle(request))
            } catch {
                reply = HostSessionReply(error: error.localizedDescription)
            }
            try channel.send(reply)
        }
    }
}
