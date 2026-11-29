import SwiftUI

/// 原生网盘目录树选择器（供文件管理「移动到…」与在线漫画 CBZ「保存到网盘」共用）
struct CloudFolderPickerSheet: View {
    let title: String
    let initialPath: String
    let onSelect: (String) -> Void

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var currentPath: String = "/115open"
    @State private var parentPath: String?
    @State private var folders: [Cd2FolderEntry] = []
    @State private var loading = false
    @State private var errorText = ""

    @State private var showNewFolderAlert = false
    @State private var newFolderName = ""
    @State private var creatingFolder = false

    private var breadcrumbs: [(label: String, path: String)] {
        let parts = currentPath.split(separator: "/").map(String.init)
        var crumbs: [(String, String)] = [("根目录", "/")]
        var acc = ""
        for p in parts {
            acc += "/\(p)"
            crumbs.append((p, acc))
        }
        return crumbs
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 面包屑导航栏
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(breadcrumbs.enumerated()), id: \.offset) { idx, c in
                            if idx > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            Button {
                                Task { await loadDir(c.path) }
                            } label: {
                                Text(c.label)
                                    .font(.caption.weight(idx == breadcrumbs.count - 1 ? .bold : .medium))
                                    .foregroundStyle(idx == breadcrumbs.count - 1 ? Color.accentColor : .secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 4)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
                .background(.ultraThinMaterial)

                Divider()

                List {
                    if let parent = parentPath, !parent.isEmpty {
                        Button {
                            Task { await loadDir(parent) }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "arrow.uturn.backward.circle")
                                    .foregroundStyle(.secondary)
                                Text("返回上一级")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if !errorText.isEmpty {
                        Text(errorText)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    if loading {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在读取目录…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } else if folders.isEmpty {
                        Text("当前目录下没有子文件夹")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(folders) { folder in
                            Button {
                                Task { await loadDir(folder.fullPath) }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "folder.fill")
                                        .foregroundStyle(.orange)
                                    Text(folder.name)
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        newFolderName = ""
                        showNewFolderAlert = true
                    } label: {
                        Image(systemName: "folder.badge.plus")
                    }
                    .disabled(loading || currentPath == "/")
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Text(currentPath)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button {
                        onSelect(currentPath)
                        dismiss()
                    } label: {
                        Label("选择当前目录", systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(loading || currentPath == "/")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial)
            }
            .alert("新建文件夹", isPresented: $showNewFolderAlert) {
                TextField("文件夹名称", text: $newFolderName)
                Button("取消", role: .cancel) {}
                Button("创建") {
                    Task { await createFolder() }
                }
            } message: {
                Text("将在 \(currentPath) 下创建新文件夹")
            }
            .task {
                let start = initialPath.trimmingCharacters(in: .whitespacesAndNewlines)
                await loadDir(start.isEmpty ? "/115open" : start)
            }
        }
    }

    @MainActor
    private func loadDir(_ target: String) async {
        guard let client = model.apiClient else { return }
        loading = true
        errorText = ""
        defer { loading = false }
        do {
            let res = try await client.listCd2Folders(path: target)
            currentPath = res.currentPath
            parentPath = res.parentPath
            folders = res.folders
        } catch {
            if target != "/115open" && target != "/" {
                if let fallback = try? await client.listCd2Folders(path: "/115open") {
                    currentPath = fallback.currentPath
                    parentPath = fallback.parentPath
                    folders = fallback.folders
                    return
                }
            }
            errorText = error.localizedDescription
        }
    }

    @MainActor
    private func createFolder() async {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let client = model.apiClient, !creatingFolder else { return }
        creatingFolder = true
        defer { creatingFolder = false }
        do {
            let created = try await client.createCd2Folder(parentPath: currentPath, name: name)
            await loadDir(created.fullPath)
        } catch {
            errorText = error.localizedDescription
        }
    }
}
