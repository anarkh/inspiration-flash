import Darwin
import Foundation
import HostsCore

func flushDNS() -> Bool {
    var success = true
    for (path, arguments) in [("/usr/bin/dscacheutil", ["-flushcache"]), ("/usr/bin/killall", ["-HUP", "mDNSResponder"])] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            success = success && process.terminationStatus == 0
        } catch { success = false }
    }
    return success
}

func apply(_ request: ApplyRequest) throws -> ApplyResult {
    let writer = HostsCommitter(hostsURL: URL(fileURLWithPath: "/private/etc/hosts"),
                                backupDirectory: URL(fileURLWithPath: "/private/var/backups/MenuBarHosts"))
    var result = try writer.apply(request)
    result.dnsFlushed = flushDNS()
    return result
}

do {
    guard geteuid() == 0 else {
        throw HostsError.io("写入工具只能通过 Hosts 的管理员授权调用。")
    }
    let arguments = CommandLine.arguments
    if arguments.count == 4, arguments[1] == "--serve", arguments[3].utf8.count <= 16_384,
       let data = Data(base64Encoded: arguments[3]) {
        let configuration = try JSONDecoder().decode(HostSessionConfiguration.self, from: data)
        try HostSessionServer.run(directory: URL(fileURLWithPath: arguments[2]), configuration: configuration, handle: apply)
    } else if arguments.count == 3, arguments[1] == "--request" {
        // Preserve compatibility while a running development instance is being updated.
        let data = try SafeFile.read(URL(fileURLWithPath: arguments[2]), limit: 16_384)
        let request = try JSONDecoder().decode(ApplyRequest.self, from: data)
        FileHandle.standardOutput.write(try JSONEncoder().encode(apply(request)))
        FileHandle.standardOutput.write(Data("\n".utf8))
    } else {
        throw HostsError.io("写入工具参数无效。")
    }
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    Darwin.exit(1)
}
