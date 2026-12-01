import AppKit
import Foundation
import HostsCore

@MainActor
final class HostsStore: ObservableObject {
    @Published private(set) var document: HostsDocument?
    @Published private(set) var isSaving = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var statusMessage = "正在读取 hosts…"
    @Published private(set) var backupPath: String?
    @Published private(set) var dnsWarning = false
    @Published private(set) var mappings: [SavedHostMapping] = []

    private let hostsURL: URL
    private let configurationURL: URL
    private let applyRequest: @Sendable (ApplyRequest) throws -> ApplyResult
    private var registry: MappingRegistry?
    private var persistedRegistry: MappingRegistry?

    init(hostsURL: URL = URL(fileURLWithPath: "/private/etc/hosts"), configurationURL: URL? = nil,
         apply: (@Sendable (ApplyRequest) throws -> ApplyResult)? = nil) {
        self.hostsURL = hostsURL
        self.configurationURL = configurationURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MenuBarHosts/mappings.json")
        self.applyRequest = apply ?? { try HostsAuthorization.apply($0) }
    }

    var enabledCount: Int { mappings.filter(\.isEnabled).count }

    func reload(clearMessage: Bool = true) {
        guard !isSaving else { return }
        do {
            let latest = try SafeFile.document(hostsURL)
            let changed = document != latest
            var latestRegistry = try registry ?? MappingRegistry.load(from: configurationURL)
            latestRegistry.reconcile(with: latest)
            try install(latestRegistry)
            document = latest
            if clearMessage || changed {
                errorMessage = nil
                statusMessage = "与 /etc/hosts 同步"
            }
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = "读取失败"
        }
    }

    func dismissError() { errorMessage = nil }

    func add(address: String, hostnames: String) async -> Bool {
        await commit(.add(address: address, hostnames: hostnames))
    }

    @discardableResult
    func setEnabled(_ enabled: Bool, mapping: SavedHostMapping) async -> Bool {
        guard let registry, let saved = registry.entries.first(where: { $0.id == mapping.id }), let document else { return false }
        if let current = registry.mapping(id: saved.id, in: document) {
            return await commit(.setEnabled(id: current.id, enabled: enabled))
        }
        // A hosts rewrite may have dropped the commented-out line. Re-enable from
        // the saved mapping rather than losing it or modifying another line's index.
        return await commit(enabled ? .add(address: saved.address, hostnames: saved.hostnames.joined(separator: " "), comment: saved.comment) : nil)
    }

    @discardableResult
    func remove(_ mapping: SavedHostMapping) async -> Bool {
        guard let registry, registry.entries.contains(where: { $0.id == mapping.id }), let document else { return false }
        let change = registry.mapping(id: mapping.id, in: document).map { HostChange.remove(id: $0.id) }
        return await commit(change, removingID: mapping.id)
    }

    private func install(_ updated: MappingRegistry) throws {
        if persistedRegistry != updated {
            try updated.save(to: configurationURL)
            persistedRegistry = updated
        }
        registry = updated
        if mappings != updated.entries { mappings = updated.entries }
    }

    @discardableResult
    private func commit(_ change: HostChange?, removingID: UUID? = nil) async -> Bool {
        guard !isSaving, let original = document, var updatedRegistry = registry else { return false }
        let updated: HostsDocument
        do {
            updated = try change?.applying(to: original) ?? original
            if let removingID { updatedRegistry.remove(id: removingID) }
            updatedRegistry.reconcile(with: updated)
            if updated == original {
                guard try SafeFile.document(hostsURL) == original else { throw HostsError.staleFile }
                try install(updatedRegistry)
                errorMessage = nil
                statusMessage = removingID == nil ? "与 /etc/hosts 同步" : "已删除映射"
                return true
            }
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
        isSaving = true
        errorMessage = nil
        statusMessage = "等待系统授权并保存…"
        guard let change else { return false }
        let request = ApplyRequest(expectedDigest: original.digest, change: change)
        let apply = applyRequest
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try apply(request)
            }.value
            isSaving = false
            // Remember the mapping before polling hosts again. Missing/disabled
            // system lines must never remove an item from the user's saved list.
            document = updated
            do {
                try install(updatedRegistry)
            } catch {
                registry = updatedRegistry
                mappings = updatedRegistry.entries
                backupPath = result.backupPath ?? backupPath
                dnsWarning = !result.dnsFlushed
                statusMessage = "hosts 已保存 · 本地列表保存失败"
                errorMessage = "hosts 已写入，但映射列表未能保存：\(error.localizedDescription)"
                return true
            }
            // Reflect actual disk contents even if another tool changed hosts after this write.
            reload()
            backupPath = result.backupPath ?? backupPath
            dnsWarning = !result.dnsFlushed
            statusMessage = result.dnsFlushed ? "已保存 · DNS 缓存已刷新" : "已保存 · DNS 缓存刷新失败"
            return true
        } catch is AuthorizationCancelled {
            isSaving = false
            reload()
            statusMessage = "已取消授权"
            return false
        } catch {
            isSaving = false
            let latest = try? SafeFile.document(hostsURL)
            let changed = latest != nil && latest != original
            reload()
            errorMessage = changed ? HostsError.staleFile.localizedDescription : error.localizedDescription
            statusMessage = "保存失败"
            return false
        }
    }
}
