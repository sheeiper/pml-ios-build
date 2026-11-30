import SwiftUI
import UIKit

private enum DupTab: String, CaseIterable, Identifiable {
    case folders = "文件夹重复"
    case ads = "疑似广告"
    var id: String { rawValue }
}

private enum DupScope: String, CaseIterable, Identifiable {
    case all = "全部"
    case pendingVsVault = "待整理 vs 已入库"
    case vault = "仅已入库"
    case creators = "创作者"
    case collections = "专题合集"
    case galleries = "写真图集"
    case comics = "漫画库"
    case movies = "影视库"

    var id: String { rawValue }
    var apiValue: String {
        switch self {
        case .all: return "all"
        case .pendingVsVault: return "pending_vs_vault"
        case .vault: return "vault"
        case .creators: return "creators"
        case .collections: return "collections"
        case .galleries: return "galleries"
        case .comics: return "comics"
        case .movies: return "movies"
        }
    }
}

struct DuplicatesView: View {
    @EnvironmentObject private var model: AppModel

    @State private var activeTab: DupTab = .folders
    @State private var scope: DupScope = .all
    @State private var granularity: String = "leaf"
    @State private var minOverlap: Double = 50
    @State private var includeIgnored = false
    @State private var sortBy = "reclaimable"

    @State private var report: FolderDuplicateReport?
    @State private var loading = false
    @State private var errorText = ""
    @State private var toastText = ""

    var body: some View {
        VStack(spacing: 0) {
            Picker("查重分区", selection: $activeTab) {
                ForEach(DupTab.allCases) { tab in
                    if tab == .folders {
                        Text("文件夹重复 (\(report?.totalPairs ?? 0))").tag(tab)
                    } else {
                        Text("疑似广告 (\(report?.adSuspectsTotal ?? 0))").tag(tab)
                    }
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)

            List {
                if !toastText.isEmpty {
                    Section {
                        Label(toastText, systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }

                if let report {
                    Section {
                        HStack {
                            kpiItem(value: "\(report.analyzedFolders)", label: "分析目录")
                            Spacer()
                            kpiItem(value: "\(report.totalPairs)", label: "重复组")
                            Spacer()
                            kpiItem(value: pmlFormatBytes(UInt64(max(0, report.totalReclaimableBytes))), label: "可省空间")
                            Spacer()
                            kpiItem(value: "\(report.adSuspectsTotal)", label: "疑似广告")
                        }
                        .padding(.vertical, 4)
                    } footer: {
                        Text("纯本地索引分析（零全量下载、零网盘改动），请复制路径后在 115 客户端手动处理。")
                    }
                }

                if !errorText.isEmpty {
                    Section {
                        Text(errorText).font(.footnote).foregroundStyle(.red)
                    }
                }

                if activeTab == .folders {
                    folderPairsContent
                } else {
                    adSuspectsContent
                }
            }
        }
        .navigationTitle("文件夹查重")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Picker("对比范围", selection: $scope) {
                        ForEach(DupScope.allCases) { s in
                            Text(s.rawValue).tag(s)
                        }
                    }
                    Picker("目录粒度", selection: $granularity) {
                        Text("专辑/底层业务目录").tag("leaf")
                        Text("创作者/一级主体目录").tag("top")
                    }
                    Picker("最低重复率", selection: $minOverlap) {
                        Text("≥ 30%").tag(30.0)
                        Text("≥ 50%").tag(50.0)
                        Text("≥ 80%").tag(80.0)
                        Text("100%").tag(100.0)
                    }
                    Picker("排序方式", selection: $sortBy) {
                        Text("可释放空间").tag("reclaimable")
                        Text("重复率从高到低").tag("overlap")
                        Text("重合文件数").tag("files")
                    }
                    Toggle("显示已忽略 (\(report?.ignoredPairsCount ?? 0))", isOn: $includeIgnored)
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                }

                Button {
                    Task { await loadReport() }
                } label: {
                    if loading { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                }
                .disabled(loading)
            }
        }
        .refreshable { await loadReport() }
        .task { await loadReport() }
        .onChange(of: scope) { _, _ in Task { await loadReport() } }
        .onChange(of: granularity) { _, _ in Task { await loadReport() } }
        .onChange(of: minOverlap) { _, _ in Task { await loadReport() } }
        .onChange(of: sortBy) { _, _ in Task { await loadReport() } }
        .onChange(of: includeIgnored) { _, _ in Task { await loadReport() } }
    }

    @ViewBuilder
    private var folderPairsContent: some View {
        let pairs = report?.pairs ?? []
        if pairs.isEmpty && !loading {
            Section {
                ContentUnavailableView(
                    "暂无重复文件夹",
                    systemImage: "checkmark.seal",
                    description: Text("当前筛选条件下的文件夹非常干净。")
                )
            }
        } else {
            ForEach(pairs) { pair in
                Section {
                    folderRow(tag: "A", folder: pair.folderA)
                    folderRow(tag: "B", folder: pair.folderB)

                    if !pair.sharedFiles.isEmpty || !pair.onlyInA.isEmpty || !pair.onlyInB.isEmpty {
                        DisclosureGroup("查看重合与独有差集") {
                            if !pair.sharedFiles.isEmpty {
                                Text("重合文件 (\(pair.overlapFiles))").font(.caption.bold()).foregroundStyle(.secondary)
                                ForEach(pair.sharedFiles.prefix(8)) { f in
                                    fileLine(f)
                                }
                            }
                            if !pair.onlyInA.isEmpty {
                                Text("仅左侧 A 独有").font(.caption.bold()).foregroundStyle(.orange)
                                ForEach(pair.onlyInA.prefix(8)) { f in
                                    fileLine(f)
                                }
                            }
                            if !pair.onlyInB.isEmpty {
                                Text("仅右侧 B 独有").font(.caption.bold()).foregroundStyle(.blue)
                                ForEach(pair.onlyInB.prefix(8)) { f in
                                    fileLine(f)
                                }
                            }
                        }
                        .font(.subheadline)
                    }

                    HStack {
                        Button(pair.ignored ? "恢复显示" : "标记忽略 / 已处理") {
                            Task { await toggleIgnore(pair) }
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(pair.ignored ? Color.blue : Color.secondary)
                    }
                } header: {
                    HStack {
                        Text(pair.relationLabel)
                            .foregroundStyle(pair.relation == "exact" ? .red : .orange)
                        Spacer()
                        Text("可省 \(pmlFormatBytes(UInt64(max(0, pair.reclaimableBytes))))")
                            .monospacedDigit()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var adSuspectsContent: some View {
        let ads = report?.adSuspects ?? []
        if ads.isEmpty && !loading {
            Section {
                ContentUnavailableView(
                    "未发现疑似广告文件",
                    systemImage: "checkmark.shield",
                    description: Text("当前筛选范围未命中广告或引流特征。")
                )
            }
        } else {
            ForEach(ads) { ad in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(ad.reason)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.red.opacity(0.14), in: Capsule())
                            .foregroundStyle(.red)
                        Spacer()
                        Text(pmlFormatBytes(UInt64(max(0, ad.sizeBytes))))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(ad.fileName).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text(ad.remotePath).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                    HStack(spacing: 12) {
                        Button("复制所在目录") { copyPath(ad.parentPath, label: "目录") }
                        Button("复制文件路径") { copyPath(ad.remotePath, label: "文件路径") }
                    }
                    .font(.caption)
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func folderRow(tag: String, folder: FolderDuplicateSummary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(tag)
                    .font(.caption2.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                Text(folder.displayName).font(.subheadline.weight(.semibold)).lineLimit(1)
                if folder.isRecommendedKeep {
                    Text("建议保留")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.18), in: Capsule())
                        .foregroundStyle(.green)
                }
                Spacer()
                Button {
                    copyPath(folder.folderPath, label: "路径 \(tag)")
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
            }
            Text(folder.folderPath)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Text("\(folder.fileCount) 个文件 · \(pmlFormatBytes(UInt64(max(0, folder.totalBytes))))")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func fileLine(_ f: FolderDuplicateFileItem) -> some View {
        HStack {
            Text(f.fileName).font(.caption).lineLimit(1)
            Spacer()
            Text(pmlFormatBytes(UInt64(max(0, f.sizeBytes))))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private func kpiItem(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.headline.monospacedDigit())
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func copyPath(_ path: String, label: String) {
        UIPasteboard.general.string = path
        toastText = "已复制\(label)：\(path)"
    }

    private func loadReport() async {
        guard let client = model.apiClient else { return }
        loading = true
        errorText = ""
        defer { loading = false }
        do {
            report = try await client.analyzeFolderDuplicates(
                scope: scope.apiValue,
                granularity: granularity,
                minOverlapPct: minOverlap,
                includeIgnored: includeIgnored,
                sortBy: sortBy,
                limit: 100
            )
        } catch {
            if !pmlIsCancellation(error) {
                errorText = error.localizedDescription
            }
        }
    }

    private func toggleIgnore(_ pair: FolderDuplicatePair) async {
        guard let client = model.apiClient else { return }
        do {
            if pair.ignored {
                try await client.unignoreFolderDuplicatePair(pairKey: pair.pairKey)
                toastText = "已恢复显示该组"
            } else {
                try await client.ignoreFolderDuplicatePair(
                    pairKey: pair.pairKey,
                    folderA: pair.folderA.folderPath,
                    folderB: pair.folderB.folderPath
                )
                toastText = "已忽略该重复组"
            }
            await loadReport()
        } catch {
            errorText = error.localizedDescription
        }
    }
}
