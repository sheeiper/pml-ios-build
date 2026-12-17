import SwiftUI

struct BrowseView: View {
    @EnvironmentObject private var model: AppModel
    @State private var status: LibraryStatus?
    @State private var modules: [LibraryModuleInfo] = []
    @State private var curator: CuratorConfig?
    @State private var loading = false
    @State private var checking = false
    @State private var notice = ""
    @State private var errorText = ""

    var body: some View {
        NavigationStack {
            List {
                Section("资料库模块") {
                    if loading && modules.isEmpty {
                        ProgressView()
                    } else if modules.isEmpty {
                        emptyHint
                    } else {
                        ForEach(modules) { module in
                            ForEach(module.allPaths, id: \.self) { path in
                                NavigationLink {
                                    DirectoryView(root: LibraryRoot(id: module.id, kind: module.kind, remotePath: path), path: path)
                                } label: {
                                    slot(module.name, path, module.symbol)
                                }
                            }
                        }
                    }
                }
                if let pendingPath = curator?.pendingPath, !pendingPath.isEmpty {
                    Section("待收纳整理") {
                        NavigationLink { PendingCurationView() } label: {
                            slot("待整理收件箱", pendingPath, "tray.and.arrow.down.fill")
                        }
                    }
                }
                if !(status?.connected ?? false) {
                    Section {
                        NavigationLink { SettingsView() } label: {
                            Label("去设置连接媒体源", systemImage: "gearshape")
                        }
                        if let status { Text(status.message).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                if !notice.isEmpty { Text(notice).font(.caption).foregroundStyle(.secondary) }
                if !errorText.isEmpty { Text(errorText).font(.footnote).foregroundStyle(.red) }
            }
            .navigationTitle("浏览")
            .task { await refresh() }
            .refreshable { await refreshAndCheckProvider() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await refreshAndCheckProvider() } } label: {
                        if checking { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                    }
                    .disabled(checking)
                }
            }
        }
    }

    private var emptyHint: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("还没有启用的资料库模块")
            Text("请到设置中的多模块资料库配置路径").font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private func slot(_ title: String, _ path: String, _ symbol: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
        } icon: { Image(systemName: symbol) }
    }

    private func refreshAndCheckProvider() async {
        guard let client = model.apiClient, !checking else { return }
        checking = true
        defer { checking = false }
        do {
            let outcomes = try await client.checkLibraryModulesForUpdates()
            await refresh()
            notice = outcomes.refreshNotice
        } catch { if !pmlIsCancellation(error) { errorText = error.localizedDescription } }
    }

    private func refresh() async {
        guard let client = model.apiClient else { return }
        loading = true
        errorText = ""
        defer { loading = false }
        do {
            var latest = try await client.libraryStatus()
            if !latest.connected && latest.configured { latest = (try? await client.restoreConnection()) ?? latest }
            status = latest
            modules = try await client.listLibraryModules().filter { $0.enabled && !$0.allPaths.isEmpty }
            curator = try? await client.curatorConfig()
        } catch { if !pmlIsCancellation(error) { errorText = error.localizedDescription } }
    }
}
