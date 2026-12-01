import Darwin
import Foundation

public enum HostChange: Codable, Sendable {
    case add(address: String, hostnames: String, comment: String? = nil)
    case setEnabled(id: Int, enabled: Bool)
    case remove(id: Int)

    public func applying(to document: HostsDocument) throws -> HostsDocument {
        switch self {
        case let .add(address, hostnames, comment): return try document.adding(address: address, hostnames: hostnames, comment: comment)
        case let .setEnabled(id, enabled): return try document.settingEnabled(enabled, id: id)
        case let .remove(id): return try document.removing(id: id)
        }
    }
}

public struct ApplyRequest: Codable, Sendable {
    public let expectedDigest: String
    public let change: HostChange

    public init(expectedDigest: String, change: HostChange) {
        self.expectedDigest = expectedDigest
        self.change = change
    }
}

public struct ApplyResult: Codable, Sendable {
    public let backupPath: String?
    public var dnsFlushed: Bool

    public init(backupPath: String?, dnsFlushed: Bool = false) {
        self.backupPath = backupPath
        self.dnsFlushed = dnsFlushed
    }
}

public enum SafeFile {
    public static func read(_ url: URL, limit: Int = HostsDocument.maximumSize) throws -> Data {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw systemError("无法读取 \(url.lastPathComponent)") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw HostsError.invalidFile }
        guard info.st_size <= limit else { throw HostsError.tooLarge }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw HostsError.tooLarge }
        return data
    }

    public static func document(_ url: URL) throws -> HostsDocument {
        guard let text = String(data: try read(url), encoding: .utf8) else { throw HostsError.invalidFile }
        return try HostsDocument(text: text)
    }
}

func systemError(_ action: String) -> HostsError {
    let code = errno
    return .io("\(action)：\(String(cString: strerror(code)))")
}

/// The executable fixes these paths to system locations; injectable URLs let tests use temporary files.
public struct HostsCommitter {
    public let hostsURL: URL
    public let backupDirectory: URL

    public init(hostsURL: URL, backupDirectory: URL) {
        self.hostsURL = hostsURL
        self.backupDirectory = backupDirectory
    }

    public func apply(_ request: ApplyRequest) throws -> ApplyResult {
        // Serialize app writers. The kernel releases this lock even if the helper crashes.
        let lockURL = backupDirectory.appendingPathComponent("write.lock")
        try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        var directoryInfo = stat()
        guard lstat(backupDirectory.path, &directoryInfo) == 0,
              (directoryInfo.st_mode & S_IFMT) == S_IFDIR, directoryInfo.st_uid == geteuid(),
              directoryInfo.st_mode & 0o022 == 0 else { throw HostsError.invalidFile }
        let lock = Darwin.open(lockURL.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard lock >= 0 else { throw systemError("无法锁定 hosts") }
        defer { Darwin.close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw systemError("无法锁定 hosts") }

        let original = try SafeFile.read(hostsURL)
        guard HostsDocument.digest(original) == request.expectedDigest else { throw HostsError.staleFile }
        guard let originalText = String(data: original, encoding: .utf8) else { throw HostsError.invalidFile }
        let updated = try request.change.applying(to: HostsDocument(text: originalText))
        let replacement = Data(updated.text.utf8)
        guard replacement != original else { return ApplyResult(backupPath: nil) }

        var originalInfo = stat()
        guard lstat(hostsURL.path, &originalInfo) == 0, (originalInfo.st_mode & S_IFMT) == S_IFREG else {
            throw HostsError.invalidFile
        }
        let backupURL = backupDirectory.appendingPathComponent("hosts-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString).bak")
        try original.write(to: backupURL, options: .withoutOverwriting)
        guard chmod(backupURL.path, mode_t(0o600)) == 0 else { throw systemError("无法保护备份文件") }

        // Write beside hosts, then rename: readers always see a complete file.
        var template = Array(hostsURL.deletingLastPathComponent().appendingPathComponent(".menubar-hosts.XXXXXX").path.utf8CString)
        let fd = mkstemp(&template)
        guard fd >= 0 else { throw systemError("无法创建临时 hosts 文件") }
        let tempPath = String(cString: template)
        defer {
            Darwin.close(fd)
            unlink(tempPath)
        }
        if geteuid() == 0 {
            guard fchown(fd, originalInfo.st_uid, originalInfo.st_gid) == 0 else { throw systemError("无法保留 hosts 所有者") }
        }
        guard fchmod(fd, originalInfo.st_mode & 0o7777) == 0 else { throw systemError("无法保留 hosts 权限") }
        try replacement.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw systemError("无法写入 hosts") }
                offset += count
            }
        }
        guard fsync(fd) == 0 else { throw systemError("无法保存 hosts") }
        guard try SafeFile.read(hostsURL) == original else { throw HostsError.staleFile }
        guard rename(tempPath, hostsURL.path) == 0 else { throw systemError("无法替换 hosts") }
        return ApplyResult(backupPath: backupURL.path)
    }
}

public enum ShellQuoting {
    public static func argument(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    public static func appleScriptString(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
