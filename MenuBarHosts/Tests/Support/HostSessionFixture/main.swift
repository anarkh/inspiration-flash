import Darwin
import Foundation
import HostsCore

// Test-only executable. Never packaged into Hosts.app; cannot modify system hosts.
do {
    let arguments = CommandLine.arguments
    guard arguments.count == 4, arguments[1] == "--serve", let data = Data(base64Encoded: arguments[3]) else {
        throw HostSessionError.invalidMessage
    }
    let configuration = try JSONDecoder().decode(HostSessionConfiguration.self, from: data)
    try HostSessionServer.run(directory: URL(fileURLWithPath: arguments[2]), configuration: configuration) { _ in
        ApplyResult(backupPath: nil, dnsFlushed: true)
    }
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
