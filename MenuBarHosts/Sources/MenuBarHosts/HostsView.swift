import AppKit
import HostsCore
import SwiftUI

struct HostsView: View {
    @ObservedObject var store: HostsStore
    @ObservedObject var layout: PanelLayout
    @State private var address = ""
    @State private var hostname = ""
    @State private var search = ""
    @FocusState private var focusedField: Field?
    private enum Field { case address, hostname }

    private var filtered: [SavedHostMapping] {
        guard !search.isEmpty else { return store.mappings }
        return store.mappings.filter {
            $0.address.localizedCaseInsensitiveContains(search) ||
            $0.hostnames.joined(separator: " ").localizedCaseInsensitiveContains(search) ||
            ($0.comment?.localizedCaseInsensitiveContains(search) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header.fixedSize(horizontal: false, vertical: true)
            Divider()
            // Header and footer stay visible; overflow remains reachable by scrolling
            // even when an error banner is present or the display is very short.
            ScrollView(.vertical) {
                panelContent
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            Divider()
            footer.fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .top)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .tint(.blue)
        .task {
            store.reload(clearMessage: false)
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
                store.reload(clearMessage: false)
            }
        }
    }

    private var panelContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("域名映射").font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("\(store.enabledCount) 启用 / \(store.mappings.count - store.enabledCount) 停用")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索域名或 IP", text: $search).textFieldStyle(.plain)
                    .accessibilityLabel("搜索映射")
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清空搜索")
                }
            }
            .font(.system(size: 12)).padding(9)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))

            mappingList

            if let error = store.errorMessage {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                    ScrollView(.vertical) {
                        Text(error).font(.system(size: 11)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(height: 48)
                    Spacer(minLength: 0)
                    Button { store.dismissError() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("关闭提示")
                }
                .padding(10).background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
            }

            addForm
            HStack(spacing: 5) {
                Image(systemName: "lock.shield")
                Text("勾选即启用；本次运行首次修改时需要管理员授权。")
            }.font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        HStack(spacing: 11) {
            if let icon = AppArtwork.icon {
                Image(nsImage: icon).resizable().interpolation(.high).scaledToFit().frame(width: 42, height: 42)
            } else {
                Image(systemName: "network").font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.blue).frame(width: 42, height: 42)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("Hosts").font(.system(size: 19, weight: .semibold))
                Text("本机域名映射").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 5) {
                if store.isSaving {
                    ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 14, height: 14)
                    Text("保存中")
                } else {
                    Circle().fill(store.errorMessage != nil || store.dnsWarning ? Color.orange : Color.green).frame(width: 6, height: 6)
                    Text(store.errorMessage == nil ? "已同步" : "请检查")
                }
            }
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(Color.primary.opacity(0.045), in: Capsule())
        }.padding(.horizontal, 16).padding(.vertical, 14)
    }

    private var mappingList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if filtered.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: search.isEmpty ? "point.3.connected.trianglepath.dotted" : "magnifyingglass")
                            .font(.system(size: 26)).foregroundStyle(.tertiary)
                        Text(search.isEmpty ? "还没有映射" : "没有找到匹配的映射")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                        if search.isEmpty { Text("在下方添加 IP 和域名即可开始。 ").font(.system(size: 11)).foregroundStyle(.tertiary) }
                    }.frame(maxWidth: .infinity).frame(height: 150)
                } else {
                    ForEach(filtered) { mapping in
                        mappingRow(mapping)
                        if mapping.id != filtered.last?.id { Divider().padding(.leading, 38) }
                    }
                }
            }
        }
        .frame(height: layout.mappingListHeight)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.07)))
        .disabled(store.isSaving)
    }

    private func mappingRow(_ mapping: SavedHostMapping) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Toggle("启用 \(mapping.hostnames.joined(separator: " "))", isOn: Binding(
                get: { mapping.isEnabled }, set: { enabled in Task { await store.setEnabled(enabled, mapping: mapping) } }
            ))
            .toggleStyle(.checkbox).labelsHidden()
            VStack(alignment: .leading, spacing: 4) {
                Text(mapping.hostnames.joined(separator: "  "))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(mapping.isEnabled ? .primary : .secondary)
                    .textSelection(.enabled).lineLimit(3)
                HStack(spacing: 6) {
                    Text(mapping.address).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    if !mapping.isEnabled { Text("已停用").font(.system(size: 9)).padding(.horizontal, 5).padding(.vertical, 1).background(Color.primary.opacity(0.05), in: Capsule()) }
                }.foregroundStyle(.secondary)
                if let comment = mapping.comment, !comment.isEmpty {
                    Text(comment).font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(1)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Button { Task { await store.remove(mapping) } } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary).frame(width: 25, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("删除这条映射")
            .accessibilityLabel("删除 \(mapping.hostnames.joined(separator: " "))")
        }
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 11)
        .help(mapping.address + " → " + mapping.hostnames.joined(separator: " "))
    }

    private var addForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("添加映射", systemImage: "plus.circle").font(.system(size: 12, weight: .semibold))
            HStack(alignment: .bottom, spacing: 9) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("IP 地址").font(.system(size: 10)).foregroundStyle(.secondary)
                    TextField("127.0.0.1", text: $address)
                        .focused($focusedField, equals: .address).onSubmit { focusedField = .hostname }
                        .accessibilityLabel("IP 地址")
                }.frame(width: 135)
                VStack(alignment: .leading, spacing: 5) {
                    Text("域名").font(.system(size: 10)).foregroundStyle(.secondary)
                    TextField("dev.example.com", text: $hostname)
                        .focused($focusedField, equals: .hostname).onSubmit { addMapping() }
                        .accessibilityLabel("域名")
                }
                Button(action: addMapping) {
                    Image(systemName: "plus").font(.system(size: 13, weight: .semibold)).frame(width: 22, height: 22)
                }
                .buttonStyle(.borderedProminent).controlSize(.small)
                .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hostname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.document == nil)
                .help("添加并启用映射").accessibilityLabel("添加映射")
            }
            .textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
            Text("支持 IPv4 / IPv6；多个域名用空格分开。")
                .font(.system(size: 10)).foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.06)))
        .disabled(store.isSaving)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Image(systemName: store.isSaving ? "arrow.triangle.2.circlepath" : "checkmark.shield")
            Text(store.statusMessage).lineLimit(1).help(store.statusMessage)
            Spacer(minLength: 0)
            Button { store.reload() } label: { Image(systemName: "arrow.clockwise") }
                .help("重新读取 hosts").accessibilityLabel("刷新映射").disabled(store.isSaving)
            Menu {
                Text("Hosts \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版")")
                Divider()
                Button("在 Finder 中查看 hosts") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: "/private/etc/hosts")])
                }
                if let path = store.backupPath {
                    Button("复制最近一次备份路径") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(path, forType: .string)
                    }
                }
                Divider()
                Button("退出 Hosts") { NSApplication.shared.terminate(nil) }
                    .disabled(store.isSaving)
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize().help("更多操作").accessibilityLabel("更多操作")
        }
        .font(.system(size: 10)).foregroundStyle(.secondary).buttonStyle(.plain)
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    private func addMapping() {
        guard !store.isSaving, !address.isEmpty, !hostname.isEmpty else { return }
        let submittedAddress = address
        let submittedHostname = hostname
        Task {
            if await store.add(address: submittedAddress, hostnames: submittedHostname) {
                address = ""
                hostname = ""
                search = ""
                focusedField = .address
            }
        }
    }
}
