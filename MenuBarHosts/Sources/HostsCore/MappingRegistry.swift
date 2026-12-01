import Foundation

public struct SavedHostMapping: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let address: String
    public let hostnames: [String]
    public fileprivate(set) var isEnabled: Bool
    public fileprivate(set) var comment: String?

    fileprivate init(_ mapping: HostMapping) {
        id = UUID()
        address = mapping.address
        hostnames = mapping.hostnames
        isEnabled = mapping.isEnabled
        comment = mapping.comment
    }

    fileprivate var key: MappingKey { MappingKey(address: address, hostnames: hostnames) }
}

private struct MappingKey: Hashable {
    let address: Data
    let hostnames: [String]

    init(address: String, hostnames: [String]) {
        self.address = HostsDocument.addressKey(address)
        self.hostnames = hostnames.map(HostsDocument.hostnameKey)
    }

    init(_ mapping: HostMapping) { self.init(address: mapping.address, hostnames: mapping.hostnames) }
}

/// The user's list survives hosts rewrites. Only an explicit remove drops a saved entry.
public struct MappingRegistry: Codable, Equatable, Sendable {
    public private(set) var entries: [SavedHostMapping] = []

    public init() {}

    public mutating func reconcile(with document: HostsDocument) {
        var candidates: [MappingKey: [Int]] = [:]
        for index in entries.indices.reversed() { candidates[entries[index].key, default: []].append(index) }
        var matched = Set<Int>()
        for mapping in document.mappings {
            let key = MappingKey(mapping)
            if let index = candidates[key]?.popLast() {
                entries[index].isEnabled = mapping.isEnabled
                entries[index].comment = mapping.comment
                matched.insert(index)
            } else {
                entries.append(SavedHostMapping(mapping))
                matched.insert(entries.count - 1)
            }
        }
        for index in entries.indices where !matched.contains(index) {
            entries[index].isEnabled = false
        }
    }

    public mutating func remove(id: UUID) { entries.removeAll { $0.id == id } }

    /// Resolve a stable UI ID to the current line, including duplicate mapping lines.
    public func mapping(id: UUID, in document: HostsDocument) -> HostMapping? {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        let key = entries[index].key
        let occurrence = entries[..<index].filter { $0.key == key }.count
        let matches = document.mappings.filter { MappingKey($0) == key }
        return matches.indices.contains(occurrence) ? matches[occurrence] : nil
    }

    public static func load(from url: URL) throws -> Self {
        guard FileManager.default.fileExists(atPath: url.path) else { return Self() }
        return try JSONDecoder().decode(Self.self, from: SafeFile.read(url, limit: 8_388_608))
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(self)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
