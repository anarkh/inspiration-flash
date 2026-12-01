import CryptoKit
import Darwin
import Foundation

public enum HostsError: LocalizedError {
    case invalidIP
    case invalidHostname(String)
    case duplicate(String)
    case staleFile
    case invalidFile
    case tooLarge
    case io(String)

    public var errorDescription: String? {
        switch self {
        case .invalidIP: return "请输入有效的 IPv4 或 IPv6 地址。"
        case .invalidHostname(let name): return "域名格式不正确：\(name)。请只填域名，不要带 https://、路径或端口。"
        case .duplicate(let name): return "\(name) 已有相同的映射，可以直接勾选启用。"
        case .staleFile: return "hosts 已被其他程序修改。已重新读取，请核对后重试。"
        case .invalidFile: return "hosts 必须是普通的 UTF-8 文本文件，不能是符号链接。"
        case .tooLarge: return "hosts 文件过大（最多支持 1 MB），未进行修改。"
        case .io(let message): return message
        }
    }
}

public struct HostMapping: Identifiable, Equatable, Sendable {
    public let id: Int
    public let address: String
    public let hostnames: [String]
    public let isEnabled: Bool
    public let comment: String?
}

/// Keeps every unedited byte, including comments, aliases, whitespace and line endings.
public struct HostsDocument: Equatable, Sendable {
    public static let maximumSize = 1_048_576

    private struct Line: Equatable, Sendable {
        var text: String
        var ending: String
    }

    private var lines: [Line]

    public init(text: String) throws {
        guard text.utf8.count <= Self.maximumSize else { throw HostsError.tooLarge }
        guard !text.contains("\0") else { throw HostsError.invalidFile }
        lines = []
        // Work with UTF-8 because Swift treats CRLF as a single Character.
        let bytes = Array(text.utf8)
        var start = 0
        for index in bytes.indices where bytes[index] == 10 {
            let hasCR = index > start && bytes[index - 1] == 13
            let end = hasCR ? index - 1 : index
            lines.append(Line(text: String(decoding: bytes[start..<end], as: UTF8.self), ending: hasCR ? "\r\n" : "\n"))
            start = index + 1
        }
        if start < bytes.count {
            lines.append(Line(text: String(decoding: bytes[start...], as: UTF8.self), ending: ""))
        }
    }

    public var text: String { lines.map { $0.text + $0.ending }.joined() }
    public var digest: String { Self.digest(Data(text.utf8)) }

    public static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public var mappings: [HostMapping] {
        lines.enumerated().compactMap { Self.parse($0.element.text, id: $0.offset) }
    }

    public func settingEnabled(_ enabled: Bool, id: Int) throws -> Self {
        guard lines.indices.contains(id), let mapping = Self.parse(lines[id].text, id: id) else {
            throw HostsError.staleFile
        }
        guard enabled != mapping.isEnabled else { return self }
        var result = self
        let original = lines[id].text
        let indentation = original.prefix(while: { $0 == " " || $0 == "\t" })
        let body = original.dropFirst(indentation.count)
        if enabled {
            // Remove exactly the disabling marker; keep indentation and inline comments.
            var uncommented = body.dropFirst()
            if uncommented.first == " " { uncommented = uncommented.dropFirst() }
            result.lines[id].text = String(indentation) + uncommented
        } else {
            result.lines[id].text = String(indentation) + "# " + body
        }
        return result
    }

    public func removing(id: Int) throws -> Self {
        guard mappings.contains(where: { $0.id == id }) else { throw HostsError.staleFile }
        var result = self
        result.lines.remove(at: id)
        return result
    }

    public func adding(address: String, hostnames: String, comment: String? = nil) throws -> Self {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isIPAddress(address) else { throw HostsError.invalidIP }
        let names = hostnames.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !names.isEmpty else { throw HostsError.invalidHostname("请输入域名") }
        var seen = Set<String>()
        for name in names {
            guard Self.isHostname(name) else { throw HostsError.invalidHostname(name) }
            let key = Self.hostnameKey(name)
            guard seen.insert(key).inserted else { throw HostsError.duplicate(name) }
            if mappings.contains(where: { Self.addressKey($0.address) == Self.addressKey(address) && $0.hostnames.contains(where: { Self.hostnameKey($0) == key }) }) {
                throw HostsError.duplicate(name)
            }
        }
        var result = self
        let ending = lines.first(where: { !$0.ending.isEmpty })?.ending ?? "\n"
        if let last = result.lines.indices.last, result.lines[last].ending.isEmpty {
            result.lines[last].ending = ending
        }
        guard comment?.contains(where: { $0.isNewline || $0 == "\0" }) != true else { throw HostsError.invalidFile }
        let suffix = comment.map { " # " + $0 } ?? ""
        result.lines.append(Line(text: address + "\t" + names.joined(separator: " ") + suffix, ending: ending))
        guard result.text.utf8.count <= Self.maximumSize else { throw HostsError.tooLarge }
        return result
    }

    public static func isIPAddress(_ value: String) -> Bool {
        if !value.contains(":") {
            let parts = value.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 4, parts.allSatisfy({
                !$0.isEmpty && ($0.count == 1 || $0.first != "0") &&
                $0.utf8.allSatisfy({ (48...57).contains($0) }) && (Int($0) ?? 256) <= 255
            }) else { return false }
        }
        var ipv4 = in_addr()
        var ipv6 = in6_addr()
        return value.withCString { inet_pton(AF_INET, $0, &ipv4) == 1 || inet_pton(AF_INET6, $0, &ipv6) == 1 }
    }

    static func addressKey(_ value: String) -> Data {
        var ipv4 = in_addr()
        var ipv6 = in6_addr()
        if value.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 {
            return withUnsafeBytes(of: ipv4) { Data($0) }
        }
        _ = value.withCString { inet_pton(AF_INET6, $0, &ipv6) }
        return withUnsafeBytes(of: ipv6) { Data($0) }
    }

    static func hostnameKey(_ value: String) -> String {
        String(value.lowercased().dropLast(value.hasSuffix(".") ? 1 : 0))
    }

    public static func isHostname(_ value: String) -> Bool {
        guard value.utf8.count <= 254, value.unicodeScalars.allSatisfy({ $0.isASCII }) else { return false }
        let name = value.hasSuffix(".") ? String(value.dropLast()) : value
        guard !name.isEmpty, name.utf8.count <= 253 else { return false }
        return name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" &&
            label.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }
        }
    }

    private static func parse(_ line: String, id: Int) -> HostMapping? {
        var body = line.drop(while: { $0 == " " || $0 == "\t" })
        let enabled = body.first != "#"
        if !enabled { body = body.dropFirst().drop(while: { $0 == " " || $0 == "\t" }) }
        let parts = body.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        guard let content = parts.first else { return nil }
        let tokens = content.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        // Existing system mappings may use names outside the add form's validation rules.
        guard tokens.count >= 2, isIPAddress(tokens[0]) else { return nil }
        return HostMapping(id: id, address: tokens[0], hostnames: Array(tokens.dropFirst()), isEnabled: enabled,
                           comment: parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : nil)
    }
}
