import SwiftUI

enum AppTab: Hashable {
    case home
    case mediaLibrary
    case shorts
    case creators
    case appCenter
}

struct RootTabView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var selection: AppTab = .home

    var body: some View {
        // 使用系统 TabView：使用 iOS 26 SDK 构建后，TabBar 会自动采用 Liquid Glass 悬浮样式。
        TabView(selection: $selection) {
            HomeView()
                .tabItem { Label("主页", systemImage: "house.fill") }
                .tag(AppTab.home)

            NavigationStack {
                MovieLibraryView()
            }
            .tabItem { Label("影视库", systemImage: "film.stack.fill") }
            .tag(AppTab.mediaLibrary)

            ShortVideosView()
                .tabItem { Label("短视频", systemImage: "play.rectangle.fill") }
                .tag(AppTab.shorts)

            AuthorsView()
                .tabItem { Label("创作者", systemImage: "person.2.fill") }
                .tag(AppTab.creators)

            NavigationStack {
                AppCenterView()
            }
            .tabItem { Label("应用中心", systemImage: "square.grid.2x2.fill") }
            .tag(AppTab.appCenter)
        }
        .id(model.settingsRevision)
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await model.reconnectIfNeeded() }
        }
    }
}

struct PlaceholderScreen: View {
    let title: String
    let subtitle: String

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                Text(title)
                    .font(.largeTitle.weight(.bold))
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(32)
            .navigationTitle(title)
        }
    }
}

struct HomePlaceholderView: View {
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("媒体源连接后，这里会显示新增文件、常看创作者与漫画馆藏。")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 14) {
                        statCard(title: "媒体", value: "—", symbol: "photo.on.rectangle")
                        statCard(title: "漫画", value: "—", symbol: "book.closed.fill")
                        statCard(title: "创作者", value: "—", symbol: "person.2.fill")
                    }
                }
                .padding(20)
            }
            .navigationTitle("首页")
        }
    }

    private func statCard(title: String, value: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.tint)
            Text(value)
                .font(.title2.weight(.semibold))
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .pmlGlassCard(cornerRadius: 20)
    }
}

struct ProfilePlaceholderView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: "play.rectangle.on.rectangle")
                            .font(.system(size: 36, weight: .semibold))
                            .foregroundStyle(.tint)
                        Text("私人媒体库").font(.headline)
                        Text("版本 \(appVersion)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                }

                Section {
                    NavigationLink {
                        AppCenterView()
                    } label: {
                        Label("应用中心", systemImage: "square.grid.2x2.fill")
                    }
                }
            }
            .navigationTitle("我的")
        }
    }

    private var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.0.0"
    }
}

struct AppCenterView: View {
    private enum Destination: String, Identifiable {
        case movies, comics, magnets, browse, pending, history, favorites, duplicates, scan, settings, telegram
        var id: String { rawValue }
    }

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 12)]
    @State private var destination: Destination?

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 12) {
                tile("漫画与图集", "book.closed.fill", .comics)
                tile("离线下载", "icloud.and.arrow.down.fill", .magnets)
                tile("文件浏览", "folder.fill", .browse)
                tile("Telegram 订阅", "paperplane.fill", .telegram)
                tile("待整理", "tray.and.arrow.down.fill", .pending)
                tile("播放记录", "clock.arrow.circlepath", .history)
                tile("收藏", "heart.fill", .favorites)
                tile("重复文件", "doc.on.doc.fill", .duplicates)
                tile("扫描中心", "arrow.clockwise.circle.fill", .scan)
                tile("设置", "gearshape.fill", .settings)
            }
            .padding(16)
        }
        .navigationTitle("应用中心")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $destination) { dest in
            switch dest {
            case .movies: MovieLibraryView()
            case .comics: ComicLibraryView()
            case .magnets: MagnetSearchView()
            case .browse: BrowseView()
            case .telegram: TelegramFeedView()
            case .pending: PendingCurationView()
            case .history: HistoryView()
            case .favorites: FavoritesView()
            case .duplicates: DuplicatesView()
            case .scan: ScanCenterView()
            case .settings: SettingsView()
            }
        }
    }

    private func tile(_ title: String, _ symbol: String, _ dest: Destination) -> some View {
        Button {
            destination = dest
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.tint)
                Text(title).font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .leading)
            .padding(14)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .pmlGlassCard(cornerRadius: 18)
        }
        .buttonStyle(PressableTileStyle())
    }
}

struct PressableTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - 磁力内部文件列表弹窗（全站共享）

struct MagnetFilesSheetTarget: Identifiable {
    var id: String { infoHash }
    let infoHash: String
    let title: String
}

struct MagnetFilesSheetView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let target: MagnetFilesSheetTarget

    @State private var loading = true
    @State private var errorMsg = ""
    @State private var data: MagnetFilesResponse?

    var body: some View {
        NavigationStack {
            List {
                if loading {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在查询公开种子元数据…").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } else if !errorMsg.isEmpty {
                    Section {
                        Text(errorMsg).font(.caption).foregroundStyle(.orange)
                    }
                } else if let data {
                    Section("文件概览") {
                        HStack {
                            Text("共 \(data.fileCount) 个文件").font(.caption.bold())
                            Spacer()
                            Text(data.totalSizeText).font(.caption.bold()).foregroundStyle(.purple)
                            Text(data.source).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Section("文件列表") {
                        ForEach(data.files) { f in
                            HStack(alignment: .top, spacing: 8) {
                                Text(f.path).font(.caption).lineLimit(3)
                                Spacer()
                                Text(f.sizeText).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("磁力文件列表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task {
                guard let client = model.apiClient else { return }
                loading = true
                errorMsg = ""
                do {
                    data = try await client.inspectMagnetFiles(infoHash: target.infoHash)
                } catch {
                    errorMsg = error.localizedDescription
                }
                loading = false
            }
        }
    }
}

// MARK: - 全网磁力聚合搜索（独立应用）

@MainActor
final class CopiedMagnetsStore: ObservableObject {
    static let shared = CopiedMagnetsStore()
    private let storageKey = "pml.copied_magnets.v1"
    @Published private(set) var keys: Set<String> = []
    private var ordered: [String] = []

    private init() {
        if let saved = UserDefaults.standard.stringArray(forKey: storageKey) {
            ordered = Array(saved.prefix(500))
            keys = Set(ordered)
        }
    }

    private func normalize(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = s.range(of: "btih:", options: .caseInsensitive) {
            let tail = s[range.upperBound...]
            let hash = tail.prefix { $0 != "&" }
            if !hash.isEmpty { return String(hash).lowercased() }
        }
        return s.lowercased()
    }

    func isCopied(_ hashOrMagnet: String) -> Bool {
        let k = normalize(hashOrMagnet)
        return !k.isEmpty && keys.contains(k)
    }

    func markCopied(_ hashOrMagnet: String) {
        let k = normalize(hashOrMagnet)
        guard !k.isEmpty else { return }
        ordered.removeAll { $0 == k }
        ordered.insert(k, at: 0)
        if ordered.count > 500 { ordered = Array(ordered.prefix(500)) }
        keys = Set(ordered)
        UserDefaults.standard.set(ordered, forKey: storageKey)
    }
}

struct MagnetSourceBucket: Identifiable {
    let id: String
    let label: String
    var loading: Bool = true
    var ok: Bool = false
    var count: Int = 0
    var elapsedMs: Int64 = 0
    var error: String = ""
    var items: [UniversalMagnetItem] = []
}

private struct PendingOfflineMagnetTarget: Identifiable {
    let id = UUID()
    let magnet: String
    let title: String?
    let key: String
}

struct MagnetSearchView: View {
    var embeddedOrganizeOnly: Bool = false
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var copiedStore = CopiedMagnetsStore.shared
    @ObservedObject private var offlineStore = OfflineHistoryStore.shared
    @AppStorage("pml.magnet.history.v1") private var historyRaw = ""

    @State private var query = ""
    @State private var category = "all"
    @State private var sort = "seeders"
    @State private var errorMsg = ""
    @State private var buckets: [MagnetSourceBucket] = []
    @State private var activeSourceId = ""
    @State private var searchGen = 0
    @State private var javDetail: MovieMetadata?
    @State private var javMagnets: [MovieMagnetItem] = []
    @State private var copiedHash = ""
    @State private var filesTarget: MagnetFilesSheetTarget?
    @State private var mainTab = 0 // 0 = 搜索, 1 = 下载, 2 = 整理
    @State private var cloudStatus: OfflineCloudStatusResponse?
    @State private var cloudItems: [CloudOfflineFile] = []
    @State private var cloudLoading = false
    @State private var cloudLoadingMore = false
    @State private var cloudError = ""
    @State private var cloudPage = 1
    @State private var cloudPageCount = 1
    @State private var dlSubTab = 0 // 0 = 正在下载, 1 = 失败, 2 = 完成记录
    @State private var batchResult: BatchOfflineSubmitResponse?
    @AppStorage("pml.archive_after_clean") private var archiveAfterClean = true
    @State private var inboxStateLoaded = false
    @State private var inboxScanStarting = false
    @State private var inboxHasScanned = false
    @State private var inboxScannedAt: Int64?
    @State private var inboxScanProgress: InboxScanProgress?
    @State private var inboxCleanJobs: [InboxCleanJob] = []
    @State private var inboxActiveCleanCount = 0
    @State private var inboxError = ""
    @State private var inboxItems: [InboxPlanItem] = []
    @State private var orgBusyPath = ""
    @State private var recomputingCategoryPath = ""
    @State private var activeInboxCategory = "all"
    @State private var offlineMovieDir = ""
    @State private var offlineCreatorPendingDir = ""
    @State private var offlineComicDir = ""
    @State private var offlineGalleryDir = ""
    @State private var offlineCollectionPendingDir = ""
    @State private var cleanPreviewTarget: InboxPlanItem?
    @State private var cleanPreviewNewName = ""
    @State private var uncheckedJunkPaths: Set<String> = []
    @State private var manualTrashPaths: Set<String> = []
    @State private var selectedCleanPaths: Set<String> = []
    @State private var selectedArchivePaths: Set<String> = []
    @State private var itemCategories: [String: String] = [:]
    @State private var customRenameMap: [String: String] = [:]
    @State private var flattenAllMap: [String: Bool] = [:]
    @State private var batchOrgRunning = false
    @State private var batchOrgProgress = ""
    @State private var organizePollTask: Task<Void, Never>?
    @State private var showRulesSheet = false
    @State private var cleanRules: [InboxCleanRule] = []
    @State private var rulesLoading = false
    @State private var rulesSaving = false
    @State private var rulesError = ""
    @State private var ruleFormType = "junk_delete"
    @State private var ruleFormPattern = ""
    @State private var ruleFormReplacement = ""
    @State private var ruleFormIsRegex = false
    @State private var ruleFormMaxSizeMb = ""
    @State private var ruleFormNote = ""
    @State private var showTrashSheet = false
    @State private var trashLoading = false
    @State private var trashError = ""
    @State private var trashData: InboxTrashResponse?
    @State private var trashRestoreDirs: [String: String] = [:]
    @State private var trashBusyKey = ""
    @State private var folderPickerTarget: CloudFolderPickerTarget?
    @State private var showOfflineSheet = false
    @State private var offlineInboxPath = "/115open/PML_Inbox"
    @State private var savedConfiguredInboxPath = "/115open/PML_Inbox"
    @State private var manualOfflineCategory: OfflineCategoryOption = .movie
    @State private var pendingOfflineTarget: PendingOfflineMagnetTarget?
    @State private var offlineManualMagnet = ""
    @State private var offlineManualTitle = ""
    @State private var offlineTasks: [OfflineDownloadTask] = []
    @State private var offlinedHashes: Set<String> = []
    @State private var offlineBusyKey = ""
    @State private var offlineMessage = ""
    @State private var offlineError = ""

    private let activeSources: [(id: String, label: String)] = [
        ("bt4g", "BT4G 中文"),
        ("dmhy", "动漫花园"),
        ("knaben", "Knaben"),
        ("nyaa", "Nyaa"),
        ("javbus", "JavBus"),
        ("sukebei", "Sukebei"),
        ("btdig", "BTDig"),
    ]

    private var inboxScanning: Bool {
        inboxScanStarting || (inboxScanProgress?.running ?? false)
    }

    private let inboxCategoryMeta: [(id: String, label: String, destination: String)] = [
        ("movie", "影视", "媒体库直达"),
        ("comic", "漫画", "漫画库直达"),
        ("gallery", "图集", "图集待整理目录"),
        ("creator", "创作者", "创作者待整理目录"),
        ("collection", "合集", "合集待整理目录"),
    ]

    private var loading: Bool { buckets.contains(where: { $0.loading }) }
    private var activeBucket: MagnetSourceBucket? {
        buckets.first(where: { $0.id == activeSourceId }) ?? buckets.first
    }

    private let categories: [(id: String, label: String)] = [
        ("all", "全部"),
        ("jav", "番号"),
        ("video", "影视"),
        ("anime", "动漫"),
        ("software", "软件"),
        ("audio_book", "书籍"),
    ]

    private var sortLabel: String {
        switch sort {
        case "size_desc": return "体积"
        case "date_desc": return "最新"
        default: return "做种"
        }
    }

    private var historyList: [String] {
        historyRaw.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    var body: some View {
        Group {
            if embeddedOrganizeOnly {
                inboxOrganizeTabView
            } else {
                VStack(spacing: 0) {
                    Picker("功能", selection: $mainTab) {
                        Text("搜索").tag(0)
                        Text("下载").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .onChange(of: mainTab) { _, newVal in
                        if newVal == 1 && cloudStatus == nil && !cloudLoading {
                            Task { await loadCloudStatus(page: 1) }
                        }
                    }

                    if mainTab == 1 {
                        cloudDownloadTabView
                    } else {
                        searchTabView
                    }
                }
                .navigationTitle("离线下载")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        NavigationLink {
                            PendingCurationView(initialStage: .inbox)
                        } label: {
                            Label("清洗收件箱", systemImage: "sparkles")
                        }
                        Button {
                            batchResult = nil
                            showOfflineSheet = true
                            Task { await loadOfflineState() }
                        } label: {
                            Label("手动添加", systemImage: "plus.circle")
                        }
                    }
                }
            }
        }
        .task {
            await loadOfflineState()
            if embeddedOrganizeOnly {
                await loadInboxOrganizeState(autoScanIfEmpty: false)
            }
        }
        .onDisappear {
            stopOrganizePolling()
        }
        .sheet(item: $filesTarget) { t in
            MagnetFilesSheetView(target: t).environmentObject(model)
        }
        .sheet(isPresented: $showOfflineSheet) {
            offlineSheetView
        }
        .sheet(item: $cleanPreviewTarget) { target in
            cleanPreviewSheetView(target)
        }
        .sheet(isPresented: $showTrashSheet) {
            trashSheetView
        }
        .sheet(isPresented: $showRulesSheet) {
            cleanRulesSheetView
        }
        .sheet(item: $pendingOfflineTarget) { target in
            OfflineCategoryPickerSheet(title: target.title ?? "选择离线分类") { option in
                Task {
                    await submitOffline(
                        magnet: target.magnet,
                        title: target.title,
                        key: target.key,
                        category: option.rawValue
                    )
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private var offlineSheetView: some View {
            NavigationStack {
                Form {
                    if !offlineError.isEmpty {
                        Section { Text(offlineError).font(.caption).foregroundStyle(.red) }
                    }
                    if !offlineMessage.isEmpty {
                        Section { Text(offlineMessage).font(.caption).foregroundStyle(.green) }
                    }
                    Section("手动粘贴多行链接（每行一条，最多 20 条）") {
                        TextField("magnet:?xt=urn:btih:...\n支持多行批量粘贴", text: $offlineManualMagnet, axis: .vertical)
                            .lineLimit(4...8)
                        Picker("离线分类", selection: $manualOfflineCategory) {
                            ForEach(OfflineCategoryOption.allCases) { opt in
                                Label(opt.title, systemImage: opt.symbol).tag(opt)
                            }
                        }
                        let baseInbox = offlineInboxPath.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                        let resolvedBase = baseInbox.isEmpty ? "/115open/PML_Inbox" : "/\(baseInbox)"
                        let previewDest = effectiveOfflineSubmitDir() ?? "\(resolvedBase)/_\(manualOfflineCategory.rawValue)"
                        Text("将离线至 \(previewDest)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                        Button {
                            Task { await submitManualBatch() }
                        } label: {
                            HStack {
                                if offlineBusyKey == "manual" { ProgressView() }
                                Text("提交到 115 离线队列")
                            }
                        }
                        .disabled(offlineManualMagnet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !offlineBusyKey.isEmpty)
                    }
                    if let res = batchResult {
                        Section("提交结果（成功 \(res.succeeded) / 失败 \(res.failed)）") {
                            ForEach(res.results) { r in
                                Label(r.message, systemImage: r.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(r.ok ? .green : .red)
                            }
                        }
                    }
                    Section("目录路径配置") {
                        dirPickerRow(label: "收件箱", text: $offlineInboxPath, field: .inbox)
                        dirPickerRow(label: "影视库直达", text: $offlineMovieDir, field: .movie)
                        dirPickerRow(label: "待整理 · 创作者", text: $offlineCreatorPendingDir, field: .creator)
                        dirPickerRow(label: "待整理 · 图集", text: $offlineGalleryDir, field: .gallery)
                        dirPickerRow(label: "待整理 · 漫画", text: $offlineComicDir, field: .comic)
                        dirPickerRow(label: "待整理 · 合集", text: $offlineCollectionPendingDir, field: .collection)
                        Button("保存全部目录") { Task { await saveInboxPath() } }
                    }
                }
                .navigationTitle("手动添加离线链接")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { Button("完成") { showOfflineSheet = false } }
                }
                .sheet(item: $folderPickerTarget) { target in
                    CloudFolderPickerSheet(
                        title: target.title,
                        initialPath: target.initialPath
                    ) { picked in
                        switch target.field {
                        case .inbox: offlineInboxPath = picked
                        case .movie: offlineMovieDir = picked
                        case .creator: offlineCreatorPendingDir = picked
                        case .gallery: offlineGalleryDir = picked
                        case .comic: offlineComicDir = picked
                        case .collection: offlineCollectionPendingDir = picked
                        }
                    }
                    .environmentObject(model)
                }
            }
    }

    private func cleanPreviewSheetView(_ target: InboxPlanItem) -> some View {
            let currentCat = effectiveCategory(for: target)
            let isFlattenAll = currentCat != "comic" && (flattenAllMap[target.fullPath] ?? false)
            return NavigationStack {
                List {
                    Section("主文件夹与分类设置") {
                        HStack {
                            Text("当前分类")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Picker("分类", selection: Binding(
                                get: { effectiveCategory(for: target) },
                                set: { newCat in
                                    Task { await handleCategoryChange(target, newCategory: newCat) }
                                }
                            )) {
                                ForEach(inboxCategoryMeta, id: \.id) { opt in
                                    Text(opt.label).tag(opt.id)
                                }
                            }
                            .pickerStyle(.menu)
                            .disabled(!recomputingCategoryPath.isEmpty || !orgBusyPath.isEmpty)
                        }
                        if currentCat != "comic" {
                            Toggle("全部展平到根目录（剥离所有子目录）", isOn: Binding(
                                get: { flattenAllMap[target.fullPath] ?? false },
                                set: { flattenAllMap[target.fullPath] = $0 }
                            ))
                            .font(.caption)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("清洗前").font(.caption2).foregroundStyle(.secondary)
                            Text(target.name).font(.caption).foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("清洗后（可手动编辑）").font(.caption2).foregroundStyle(.green)
                            TextField("规范名称", text: $cleanPreviewNewName)
                                .font(.subheadline)
                        }
                    }

                    Section("清洗前 · 原文件列表（点选可保留或手动剔除）") {
                        ForEach(target.keptFiles, id: \.fullPath) { kf in
                            let manualTrash = manualTrashPaths.contains(kf.fullPath)
                            Button {
                                if manualTrash { manualTrashPaths.remove(kf.fullPath) }
                                else { manualTrashPaths.insert(kf.fullPath) }
                            } label: {
                                HStack {
                                    Image(systemName: manualTrash ? "trash.circle.fill" : "doc")
                                        .foregroundStyle(manualTrash ? .red : .secondary)
                                    Text(relativePath(kf.fullPath, root: target.fullPath))
                                        .font(.caption)
                                        .strikethrough(manualTrash)
                                        .foregroundStyle(manualTrash ? Color.red : Color.primary)
                                    Spacer()
                                    Text(manualTrash ? "手动剔除" : kf.sizeText)
                                        .font(.caption2)
                                        .foregroundStyle(manualTrash ? Color.red : Color.secondary)
                                }
                            }
                        }
                        ForEach(target.junkFiles, id: \.fullPath) { jf in
                            junkFileRow(jf, root: target.fullPath)
                        }
                    }

                    Section("清洗后 · 最终目录预览") {
                        let finalTitle = cleanPreviewNewName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? target.suggestedName : cleanPreviewNewName.trimmingCharacters(in: .whitespacesAndNewlines)
                        Label("\(finalTitle)/", systemImage: "folder.fill")
                            .font(.caption.bold())
                            .foregroundStyle(.green)
                        let afterList = computeCleanAfterRows(target, flattenAll: isFlattenAll)
                        ForEach(afterList, id: \.fullPath) { row in
                            HStack {
                                Image(systemName: row.renamed ? "pencil.circle.fill" : "checkmark.circle.fill")
                                    .foregroundStyle(row.renamed ? .blue : .green)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.rel).font(.caption)
                                    if row.renamed {
                                        Text("已去除网站水印").font(.caption2).foregroundStyle(.blue)
                                    } else if row.rescued {
                                        Text("手动保留").font(.caption2).foregroundStyle(.yellow)
                                    }
                                }
                                Spacer()
                                Text(row.sizeText).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .navigationTitle("清洗前后整体对比")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("取消") { cleanPreviewTarget = nil }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            Task {
                                await enqueueSingleClean(
                                    target,
                                    customName: cleanPreviewNewName,
                                    excludedTrash: uncheckedJunkPaths,
                                    flattenAll: isFlattenAll
                                )
                                cleanPreviewTarget = nil
                            }
                        } label: {
                            if orgBusyPath == target.fullPath {
                                ProgressView().controlSize(.mini)
                            } else {
                                Text("提交后台清洗").bold()
                            }
                        }
                        .disabled(!orgBusyPath.isEmpty || !recomputingCategoryPath.isEmpty)
                    }
                }
            }
    }

    private var cleanRulesSheetView: some View {
        NavigationStack {
            List {
                if !rulesError.isEmpty {
                    Section {
                        Text(rulesError).font(.caption).foregroundStyle(.red)
                    }
                }

                Section("新增自定义清洗规则") {
                    Picker("规则类型", selection: $ruleFormType) {
                        Text("自动删广告").tag("junk_delete")
                        Text("保护防误删").tag("keep_whitelist")
                        Text("去水印/替换").tag("rename_strip")
                        Text("保持原名").tag("rename_protect")
                    }
                    TextField("匹配关键词或正则表达式", text: $ruleFormPattern)
                        .font(.caption)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if ruleFormType == "rename_strip" {
                        TextField("替换为（留空表示删除匹配文字）", text: $ruleFormReplacement)
                            .font(.caption)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                    if ruleFormType == "junk_delete" {
                        TextField("仅删除小于等于此 MB 的文件（可选）", text: $ruleFormMaxSizeMb)
                            .font(.caption)
                            .keyboardType(.decimalPad)
                    }
                    Toggle("启用正则匹配", isOn: $ruleFormIsRegex)
                        .font(.caption)
                    TextField("备注说明（可选）", text: $ruleFormNote)
                        .font(.caption)
                    Button {
                        Task { await saveNewCleanRule() }
                    } label: {
                        HStack {
                            if rulesSaving { ProgressView().controlSize(.mini) }
                            Label("保存规则并即时重算", systemImage: "plus.circle.fill")
                        }
                    }
                    .disabled(ruleFormPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || rulesSaving)
                }

                Section("已保存规则 (\(cleanRules.count))") {
                    if rulesLoading && cleanRules.isEmpty {
                        ProgressView("读取规则中…")
                    } else if cleanRules.isEmpty {
                        Text("暂无自定义规则").font(.caption).foregroundStyle(.secondary)
                    } else {
                        ForEach(cleanRules) { rule in
                            HStack(alignment: .top, spacing: 8) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(ruleTypeLabel(rule.ruleType))
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.16), in: Capsule())
                                        if rule.isRegex {
                                            Text("正则")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        if let mb = rule.maxSizeMb, rule.ruleType == "junk_delete" {
                                            Text("≤ \(mb)MB")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Text(rule.pattern)
                                        .font(.caption.monospaced())
                                        .lineLimit(2)
                                    if let note = rule.note, !note.isEmpty {
                                        Text(note)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Toggle("", isOn: Binding(
                                    get: { rule.enabled },
                                    set: { _ in Task { await toggleCleanRuleEnabled(rule) } }
                                ))
                                .labelsHidden()
                                Button(role: .destructive) {
                                    Task { await removeCleanRule(rule) }
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.caption)
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
            .navigationTitle("清洗规则库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("刷新") { Task { await loadCleanRules() } }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showRulesSheet = false }
                }
            }
            .task {
                if cleanRules.isEmpty {
                    await loadCleanRules()
                }
            }
        }
    }

    private func junkFileRow(_ jf: InboxFileEntry, root: String) -> some View {
        let rescued = uncheckedJunkPaths.contains(jf.fullPath)
        return Button {
            if rescued { uncheckedJunkPaths.remove(jf.fullPath) }
            else { uncheckedJunkPaths.insert(jf.fullPath) }
        } label: {
            HStack {
                Image(systemName: rescued ? "square" : "checkmark.square.fill")
                    .foregroundStyle(rescued ? .yellow : .red)
                VStack(alignment: .leading, spacing: 2) {
                    Text(relativePath(jf.fullPath, root: root))
                        .font(.caption)
                        .strikethrough(!rescued)
                        .foregroundStyle(rescued ? Color.primary : Color.red)
                    Text(rescued ? "已取消（保留）" : "\(jf.sizeText) · \(jf.reason)")
                        .font(.caption2)
                        .foregroundStyle(rescued ? Color.yellow : Color.secondary)
                }
            }
        }
    }

    private var trashSheetView: some View {
            NavigationStack {
                List {
                    if !trashError.isEmpty {
                        Section { Text(trashError).font(.caption).foregroundStyle(.red) }
                    }
                    if trashLoading && trashData == nil {
                        Section {
                            HStack {
                                Spacer()
                                ProgressView("正在读取 _Trash 垃圾箱…")
                                Spacer()
                            }
                        }
                    } else if let td = trashData, td.groups.isEmpty && td.looseItems.isEmpty {
                        Section {
                            ContentUnavailableView("垃圾箱为空", systemImage: "checkmark.circle")
                        }
                    } else if let td = trashData {
                        ForEach(td.groups) { g in
                            Section {
                                TextField(
                                    "还原目标路径",
                                    text: Binding(
                                        get: { trashRestoreDirs[g.groupPath] ?? g.suggestedRestoreDir },
                                        set: { trashRestoreDirs[g.groupPath] = $0 }
                                    )
                                )
                                .font(.caption)
                                ForEach(g.items) { item in
                                    HStack {
                                        Image(systemName: item.isDir ? "folder" : "doc")
                                            .foregroundStyle(.secondary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.name).font(.caption).lineLimit(2)
                                            Text(item.sizeText).font(.caption2).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Button("还原") {
                                            let dest = trashRestoreDirs[g.groupPath] ?? g.suggestedRestoreDir
                                            Task { await runRestoreTrash(paths: [item.fullPath], targetDir: dest, busyKey: item.fullPath) }
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                        .disabled(!trashBusyKey.isEmpty)
                                    }
                                }
                                Button {
                                    let dest = trashRestoreDirs[g.groupPath] ?? g.suggestedRestoreDir
                                    Task { await runRestoreTrash(paths: g.items.map { $0.fullPath }, targetDir: dest, busyKey: g.groupPath) }
                                } label: {
                                    HStack {
                                        if trashBusyKey == g.groupPath { ProgressView().controlSize(.mini) }
                                        Label("一键还原整组 (\(g.items.count) 项)", systemImage: "arrow.uturn.backward.circle")
                                    }
                                }
                                .disabled(!trashBusyKey.isEmpty)
                            } header: {
                                Text("\(g.groupName) · \(g.restoreDirExists ? "原目录存在" : "自动新建")")
                            }
                        }
                        if !td.looseItems.isEmpty {
                            Section("零散文件") {
                                ForEach(td.looseItems) { item in
                                    HStack {
                                        Text(item.name).font(.caption)
                                        Spacer()
                                        Button("还原") {
                                            Task { await runRestoreTrash(paths: [item.fullPath], targetDir: td.inboxPath, busyKey: item.fullPath) }
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                        .disabled(!trashBusyKey.isEmpty)
                                    }
                                }
                            }
                        }
                    }
                }
                .navigationTitle("回收站 (_Trash)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("刷新") { Task { await loadTrash() } }
                            .disabled(trashLoading)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { showTrashSheet = false }
                    }
                }
            }
    }

    private var searchTabView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // 简洁搜索框 + 排序菜单
                HStack(spacing: 8) {
                    TextField("搜索影片、动漫、软件或番号…", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.search)
                        .onSubmit { Task { await runSearch() } }
                    Button {
                        Task { await runSearch() }
                    } label: {
                        if loading {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("搜索")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                    .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.horizontal, 14)

                // 单行分类条 + 内联排序
                HStack(spacing: 8) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(categories, id: \.id) { c in
                                Button {
                                    category = c.id
                                    if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        Task { await runSearch() }
                                    }
                                } label: {
                                    Text(c.label)
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 6)
                                        .background(category == c.id ? Color.blue : Color.secondary.opacity(0.14), in: Capsule())
                                        .foregroundStyle(category == c.id ? .white : .primary)
                                }
                            }
                        }
                    }
                    Menu {
                        Button("做种最多") { sort = "seeders"; if !query.isEmpty { Task { await runSearch() } } }
                        Button("体积最大") { sort = "size_desc"; if !query.isEmpty { Task { await runSearch() } } }
                        Button("最新发布") { sort = "date_desc"; if !query.isEmpty { Task { await runSearch() } } }
                    } label: {
                        Label(sortLabel, systemImage: "arrow.up.arrow.down")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(Color.secondary.opacity(0.14), in: Capsule())
                            .foregroundStyle(.primary)
                    }
                }
                .padding(.horizontal, 14)

                // 搜索历史（未搜时展示）
                if buckets.isEmpty && !historyList.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("最近搜索", systemImage: "clock.arrow.circlepath")
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("清空") { historyRaw = "" }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(historyList, id: \.self) { term in
                                    Button(term) {
                                        query = term
                                        Task { await runSearch() }
                                    }
                                    .font(.caption)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.secondary.opacity(0.14), in: Capsule())
                                    .foregroundStyle(.primary)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                }

                if !offlineMessage.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(offlineMessage)
                            .font(.caption)
                            .foregroundStyle(.primary)
                        Spacer()
                        Button {
                            offlineMessage = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(.horizontal, 14)
                }

                if !offlineError.isEmpty {
                    Text(offlineError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 14)
                }

                if !errorMsg.isEmpty {
                    Text(errorMsg)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 14)
                }

                // 分源标签栏（先返回先展示，其他源转圈，不同源不混排）
                if !buckets.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(buckets) { b in
                                Button {
                                    activeSourceId = b.id
                                } label: {
                                    HStack(spacing: 5) {
                                        if b.loading {
                                            ProgressView().controlSize(.mini)
                                        } else {
                                            Image(systemName: b.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                                .foregroundStyle(b.ok ? .green : .red)
                                        }
                                        Text(b.label)
                                        if !b.loading {
                                            Text("\(b.count)")
                                                .fontWeight(.bold)
                                        }
                                    }
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        activeBucket?.id == b.id ? Color.blue.opacity(0.22) : Color.secondary.opacity(0.12),
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule().stroke(activeBucket?.id == b.id ? Color.blue : Color.clear, lineWidth: 1)
                                    )
                                    .foregroundStyle(.primary)
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                    }
                }

                if let active = activeBucket {
                    if active.loading {
                        ProgressView("正在检索「\(active.label)」…")
                            .frame(maxWidth: .infinity)
                            .padding(.top, 36)
                    } else if active.items.isEmpty {
                        ContentUnavailableView(
                            "「\(active.label)」暂无匹配磁力",
                            systemImage: "link.badge.plus",
                            description: Text("可点击上方其他数据源切换查看，或缩短关键词重试。")
                        )
                        .padding(.top, 30)
                    } else {
                        LazyVStack(spacing: 10) {
                            ForEach(active.items) { item in
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(alignment: .top, spacing: 6) {
                                        Text(item.tracker)
                                            .font(.system(size: 10, weight: .bold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(trackerColor(item.source).opacity(0.2), in: RoundedRectangle(cornerRadius: 4))
                                            .foregroundStyle(trackerColor(item.source))
                                        if item.cnSub == true {
                                            Text("中字")
                                                .font(.system(size: 9, weight: .bold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 2)
                                                .background(Color.pink.opacity(0.22), in: RoundedRectangle(cornerRadius: 4))
                                                .foregroundStyle(.pink)
                                        }
                                        if item.hd == true {
                                            Text("HD")
                                                .font(.system(size: 9, weight: .bold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 2)
                                                .background(Color.blue.opacity(0.22), in: RoundedRectangle(cornerRadius: 4))
                                                .foregroundStyle(.blue)
                                        }
                                        Text(item.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(3)
                                    }

                                    HStack(spacing: 10) {
                                        Text(item.sizeText)
                                            .font(.caption.bold())
                                        Label("\(item.seeders)", systemImage: "arrow.up")
                                            .font(.caption.bold())
                                            .foregroundStyle(.green)
                                        Label("\(item.leechers)", systemImage: "arrow.down")
                                            .font(.caption)
                                            .foregroundStyle(.orange)
                                        if !item.pubDate.isEmpty {
                                            Text(item.pubDate)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if !item.category.isEmpty {
                                            Text(item.category)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }

                                    HStack(spacing: 8) {
                                        let alreadyOff = offlinedHashes.contains(item.infoHash.lowercased())
                                            || offlineStore.isOfflined(item.infoHash)
                                            || offlineStore.isOfflined(item.magnet)
                                        Button {
                                            pendingOfflineTarget = PendingOfflineMagnetTarget(
                                                magnet: item.magnet,
                                                title: item.title,
                                                key: item.infoHash
                                            )
                                        } label: {
                                            if offlineBusyKey == item.infoHash {
                                                ProgressView().controlSize(.mini)
                                            } else {
                                                Label(
                                                    alreadyOff ? "已离线" : "离线",
                                                    systemImage: alreadyOff ? "checkmark.icloud.fill" : "icloud.and.arrow.down"
                                                )
                                                .font(.caption.bold())
                                                .lineLimit(1)
                                                .fixedSize(horizontal: true, vertical: false)
                                            }
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                        .tint(alreadyOff ? .green : .blue)
                                        .disabled(!offlineBusyKey.isEmpty)
                                        .layoutPriority(1)

                                        Button {
                                            UIPasteboard.general.string = item.magnet
                                            copiedHash = item.infoHash
                                            copiedStore.markCopied(item.infoHash)
                                        } label: {
                                            Label(
                                                copiedStore.isCopied(item.infoHash) ? "已复制" : "复制",
                                                systemImage: copiedStore.isCopied(item.infoHash) ? "checkmark" : "doc.on.doc"
                                            )
                                            .font(.caption.bold())
                                            .lineLimit(1)
                                            .fixedSize(horizontal: true, vertical: false)
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        .tint(copiedStore.isCopied(item.infoHash) ? .green : .secondary)

                                        Button {
                                            filesTarget = MagnetFilesSheetTarget(infoHash: item.infoHash, title: item.title)
                                        } label: {
                                            Label("文件", systemImage: "folder")
                                                .font(.caption)
                                                .lineLimit(1)
                                                .fixedSize(horizontal: true, vertical: false)
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)

                                        Spacer(minLength: 0)

                                        ShareLink(item: item.magnet) {
                                            Image(systemName: "square.and.arrow.up")
                                                .font(.caption)
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                    }
                                }
                                .padding(12)
                                .pmlGlassCard(cornerRadius: 14)
                            }
                        }
                        .padding(.horizontal, 14)
                    }
                } else {
                    ContentUnavailableView(
                        "全网磁力分源搜索",
                        systemImage: "link.circle.fill",
                        description: Text("独立并发检索 BT4G 中文、动漫花园、Knaben 与 Nyaa，先返回先展示。")
                    )
                    .padding(.top, 36)
                }
            }
            .padding(.vertical, 10)
        }
    }

    private var cloudDownloadTabView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // 配额卡片
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("云下载配额").font(.subheadline.bold())
                        Spacer()
                        Button {
                            Task { await loadCloudStatus(page: 1, append: false) }
                        } label: {
                            if cloudLoading {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    let used = cloudStatus?.quota.used ?? 0
                    let total = max(1, cloudStatus?.quota.total ?? 1)
                    ProgressView(value: Double(min(used, total)), total: Double(total))
                        .tint(.blue)
                    HStack {
                        if let st = cloudStatus {
                            Text("已使用 \(st.quota.used) / 总配额 \(st.quota.total)")
                                .font(.caption2).foregroundStyle(.secondary)
                            Spacer()
                            Text("任务总数: \(st.totalCount)")
                                .font(.caption2).foregroundStyle(.secondary)
                        } else {
                            Text("点击刷新读取 115 云下载配额…")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(12)
                .pmlGlassCard(cornerRadius: 14)

                if !cloudError.isEmpty {
                    Text(cloudError).font(.caption).foregroundStyle(.red)
                }

                let dlItems = cloudItems.filter { $0.statusCategory == "downloading" }
                let failItems = cloudItems.filter { $0.statusCategory == "failed" }
                let doneItems = cloudItems.filter { $0.statusCategory == "completed" }
                let shown = dlSubTab == 0 ? dlItems : (dlSubTab == 1 ? failItems : doneItems)

                Picker("状态", selection: $dlSubTab) {
                    Text("正在下载 (\(dlItems.count))").tag(0)
                    Text("失败 (\(failItems.count))").tag(1)
                    Text("完成 (\(cloudStatus?.totalCount ?? Int64(doneItems.count)))").tag(2)
                }
                .pickerStyle(.segmented)

                if cloudLoading && cloudStatus == nil {
                    ProgressView("加载 115 云下载任务…")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 36)
                } else if shown.isEmpty {
                    ContentUnavailableView("暂无离线任务", systemImage: "tray")
                        .padding(.top, 24)
                } else {
                    LazyVStack(spacing: 8) {
                        ForEach(shown) { it in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .top) {
                                    Text(it.name)
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(2)
                                    Spacer()
                                    Text(it.statusCategory == "completed" ? "已完成" : (it.statusCategory == "downloading" ? "\(Int(it.percentDone))%" : "失败"))
                                        .font(.caption2.bold())
                                        .foregroundStyle(it.statusCategory == "completed" ? .green : (it.statusCategory == "downloading" ? .blue : .red))
                                }
                                ProgressView(value: it.percentDone, total: 100)
                                    .tint(it.statusCategory == "completed" ? .green : (it.statusCategory == "downloading" ? .blue : .red))
                                Text(it.sizeText)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(10)
                            .pmlGlassCard(cornerRadius: 12)
                            .onAppear {
                                if it.id == shown.last?.id && cloudPage < cloudPageCount && !cloudLoading && !cloudLoadingMore {
                                    Task { await loadCloudStatus(page: cloudPage + 1, append: true) }
                                }
                            }
                        }
                    }

                    if cloudLoadingMore {
                        ProgressView("加载更多任务…")
                            .font(.caption2)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .refreshable {
            await loadCloudStatus(page: 1, append: false)
        }
    }

    private var inboxOrganizeTabView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                inboxHeaderCard

                if !inboxError.isEmpty {
                    Text(inboxError).font(.caption).foregroundStyle(.red)
                }
                if !offlineMessage.isEmpty {
                    Text(offlineMessage).font(.caption).foregroundStyle(.green)
                }

                if let scan = inboxScanProgress, scan.running {
                    inboxScanBanner(scan)
                }

                if !inboxCleanJobs.isEmpty {
                    inboxQueuePanel
                }

                if !inboxStateLoaded && !inboxHasScanned {
                    HStack {
                        Spacer()
                        ProgressView("正在读取服务端整理快照…")
                        Spacer()
                    }
                    .padding(.top, 24)
                } else if !inboxHasScanned && !inboxScanning {
                    ContentUnavailableView("后台整理收件箱", systemImage: "folder.badge.gearshape", description: Text("点击上方「刷新清单」启动服务端后台安全扫描"))
                        .padding(.top, 24)
                } else if inboxItems.isEmpty && !inboxScanning {
                    ContentUnavailableView("收件箱已整理干净", systemImage: "checkmark.circle")
                        .padding(.top, 24)
                } else {
                    if !batchOrgProgress.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.mini)
                            Text(batchOrgProgress)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.blue)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    }

                    inboxCategoryFilterBar

                    let pendingAll = inboxItems.filter { $0.needsClean }
                    let readyAll = inboxItems.filter { !$0.needsClean }
                    let pending = activeInboxCategory == "all"
                        ? pendingAll
                        : pendingAll.filter { effectiveCategory(for: $0) == activeInboxCategory }
                    let ready = activeInboxCategory == "all"
                        ? readyAll
                        : readyAll.filter { effectiveCategory(for: $0) == activeInboxCategory }

                    if pending.isEmpty && ready.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "line.3.horizontal.decrease.circle")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                            Text("当前分类下暂无待整理项目")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("查看全部分类") {
                                activeInboxCategory = "all"
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    } else {
                        if !pending.isEmpty {
                            inboxPendingSection(pending)
                        }
                        if !ready.isEmpty {
                            inboxReadySection(ready)
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .refreshable {
            await loadInboxOrganizeState(autoScanIfEmpty: false, preserveEdits: true, silent: true)
        }
    }

    private var inboxHeaderCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("收件箱清洗（多端后台同步）").font(.subheadline.bold())
                    Text(offlineInboxPath).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    showRulesSheet = true
                    Task { await loadCleanRules() }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("清洗规则")

                Button {
                    showTrashSheet = true
                    Task { await loadTrash() }
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("回收站")

                Button {
                    Task { await runStartInboxScan() }
                } label: {
                    if inboxScanning {
                        ProgressView().controlSize(.mini)
                    } else {
                        Label("刷新清单", systemImage: "arrow.clockwise")
                            .font(.caption.bold())
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(inboxScanning)
            }
            HStack {
                Text("上次同步：\(formatRelativeScanTime(inboxScannedAt)) · 垃圾仅移入 _Trash")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("目标目录") {
                    showOfflineSheet = true
                }
                .font(.caption2.bold())
            }
        }
        .padding(12)
        .pmlGlassCard(cornerRadius: 14)
    }

    private func inboxScanBanner(_ scan: InboxScanProgress) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.mini)
            VStack(alignment: .leading, spacing: 2) {
                Text(scan.totalItems > 0
                     ? "服务端后台扫描中 (\(scan.scannedItems)/\(scan.totalItems))"
                     : "服务端后台扫描中…")
                    .font(.caption.bold())
                if !scan.currentName.isEmpty {
                    Text(scan.currentName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }

    private var inboxQueuePanel: some View {
        let finishedCount = inboxCleanJobs.filter { $0.status == "done" || $0.status == "failed" }.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(
                    inboxActiveCleanCount > 0
                        ? "后台清洗队列（进行中 \(inboxActiveCleanCount) 项）"
                        : "后台清洗队列（最近 \(inboxCleanJobs.count) 项）",
                    systemImage: inboxActiveCleanCount > 0 ? "gearshape.2.fill" : "checkmark.circle.fill"
                )
                .font(.caption.bold())
                Spacer()
                if finishedCount > 0 {
                    Button("清除已完成") {
                        Task { await runClearFinishedCleanJobs() }
                    }
                    .font(.caption2.bold())
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
            ForEach(inboxCleanJobs.prefix(8)) { job in
                HStack(spacing: 8) {
                    Text(cleanJobStatusLabel(job.status))
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(cleanJobStatusColor(job.status).opacity(0.16), in: Capsule())
                        .foregroundStyle(cleanJobStatusColor(job.status))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(job.itemName).font(.caption.weight(.semibold)).lineLimit(1)
                        Text(cleanJobSubtitle(job))
                            .font(.caption2)
                            .foregroundStyle(job.status == "failed" ? Color.red : Color.secondary)
                            .lineLimit(2)
                        if job.status == "running" && job.progressTotal > 0 {
                            ProgressView(value: Double(job.progressDone), total: Double(job.progressTotal))
                                .progressViewStyle(.linear)
                        }
                    }
                }
            }
        }
        .padding(12)
        .pmlGlassCard(cornerRadius: 12)
    }

    private var inboxCategoryFilterBar: some View {
        let counts = inboxCategoryCounts
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                inboxCategoryPill(id: "all", label: "全部", count: counts["all"] ?? inboxItems.count)
                ForEach(inboxCategoryMeta, id: \.id) { opt in
                    inboxCategoryPill(id: opt.id, label: opt.label, count: counts[opt.id] ?? 0)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func inboxCategoryPill(id: String, label: String, count: Int) -> some View {
        let isActive = activeInboxCategory == id
        return Button {
            activeInboxCategory = id
        } label: {
            HStack(spacing: 5) {
                Text(label).font(.caption.bold())
                Text("\(count)")
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(isActive ? Color.white.opacity(0.24) : Color.secondary.opacity(0.16), in: Capsule())
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(isActive ? Color.accentColor : Color.secondary.opacity(0.12), in: Capsule())
            .foregroundStyle(isActive ? Color.white : (count == 0 ? Color.secondary : Color.primary))
        }
        .buttonStyle(.plain)
    }

    private func inboxPendingSection(_ pending: [InboxPlanItem]) -> some View {
        let allCleanSelected = !pending.isEmpty && pending.allSatisfy { selectedCleanPaths.contains($0.fullPath) }
        let selCleanCount = pending.filter { selectedCleanPaths.contains($0.fullPath) }.count
        let groups = buildInboxCategoryGroups(pending)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    if allCleanSelected {
                        for it in pending { selectedCleanPaths.remove(it.fullPath) }
                    } else {
                        for it in pending { selectedCleanPaths.insert(it.fullPath) }
                    }
                } label: {
                    Label(allCleanSelected ? "取消全选" : "全选", systemImage: allCleanSelected ? "checkmark.circle.fill" : "circle")
                        .font(.caption.bold())
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Text("① 待清洗 (\(selCleanCount)/\(pending.count))")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    Task { await runBatchClean(pending) }
                } label: {
                    Label("后台批量清洗", systemImage: "sparkles")
                        .font(.caption.bold())
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(selCleanCount == 0 || batchOrgRunning || !orgBusyPath.isEmpty || !recomputingCategoryPath.isEmpty)
            }

            Toggle(isOn: $archiveAfterClean) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("清洗后自动归档").font(.caption.bold())
                    Text("提交清洗时同时按各条目当前分类自动归档").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .pmlGlassCard(cornerRadius: 10)

            ForEach(groups) { grp in
                if activeInboxCategory == "all" {
                    inboxCategoryGroupHeader(grp, isArchiveSection: false)
                }
                ForEach(grp.items) { it in
                    inboxPendingCard(it)
                }
            }
        }
    }

    private func inboxPendingCard(_ it: InboxPlanItem) -> some View {
        let isChecked = selectedCleanPaths.contains(it.fullPath)
        let activeJob = activeCleanJob(for: it.fullPath)
        let cat = effectiveCategory(for: it)
        let displayNewName = customRenameMap[it.fullPath] ?? it.suggestedName
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Button {
                    if isChecked { selectedCleanPaths.remove(it.fullPath) }
                    else { selectedCleanPaths.insert(it.fullPath) }
                } label: {
                    Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isChecked ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)
                .disabled(activeJob != nil)

                Text(it.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Spacer()
                if let job = activeJob {
                    Text(job.status == "running" ? "清洗中 \(job.progressDone)/\(job.progressTotal)" : "排队中")
                        .font(.caption2.bold())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.blue.opacity(0.16), in: Capsule())
                        .foregroundStyle(.blue)
                }
            }

            HStack(spacing: 8) {
                Text("当前分类").font(.caption2).foregroundStyle(.secondary)
                Picker("分类", selection: Binding(
                    get: { cat },
                    set: { newCat in Task { await handleCategoryChange(it, newCategory: newCat) } }
                )) {
                    ForEach(inboxCategoryMeta, id: \.id) { opt in
                        Text(opt.label).tag(opt.id)
                    }
                }
                .pickerStyle(.menu)
                .disabled(activeJob != nil || !recomputingCategoryPath.isEmpty || !orgBusyPath.isEmpty || batchOrgRunning)

                if it.presetCategory != nil {
                    Text("已定性")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.16), in: Capsule())
                        .foregroundStyle(.green)
                }
                Spacer()
                if recomputingCategoryPath == it.fullPath {
                    ProgressView().controlSize(.mini)
                } else if archiveAfterClean {
                    Text(categoryDestinationLabel(cat))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Text("规范名称 → \(displayNewName)").font(.caption).foregroundStyle(.blue)
            HStack(spacing: 8) {
                Text("保留 \(it.keptFiles.count) 项（\(it.totalSizeText)） · 移入 _Trash \(it.junkFiles.count) 项")
                    .font(.caption2).foregroundStyle(.secondary)
                if let lv = it.flattenLevels, lv > 0 {
                    Text("剥离 \(lv) 层空壳")
                        .font(.caption2)
                        .foregroundStyle(.cyan)
                }
            }

            if let renames = it.fileRenames, !renames.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("文件去水印预览（\(renames.count) 项）")
                        .font(.caption2.bold())
                        .foregroundStyle(.blue)
                    ForEach(renames.prefix(3)) { fr in
                        Text("\(fr.oldName) → \(fr.newName)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            Button {
                cleanPreviewNewName = displayNewName
                uncheckedJunkPaths = []
                manualTrashPaths = []
                cleanPreviewTarget = it
            } label: {
                if orgBusyPath == it.fullPath || activeJob?.status == "running" {
                    ProgressView().controlSize(.mini)
                } else {
                    Label(activeJob != nil ? "后台清洗中…" : "对比并清洗", systemImage: "sparkles")
                        .font(.caption.bold())
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(batchOrgRunning || activeJob != nil || !orgBusyPath.isEmpty || !recomputingCategoryPath.isEmpty)
        }
        .padding(12)
        .pmlGlassCard(cornerRadius: 12)
    }

    private func inboxReadySection(_ ready: [InboxPlanItem]) -> some View {
        let allReadySelected = !ready.isEmpty && ready.allSatisfy { selectedArchivePaths.contains($0.fullPath) }
        let selReadyCount = ready.filter { selectedArchivePaths.contains($0.fullPath) }.count
        let groups = buildInboxCategoryGroups(ready)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    if allReadySelected {
                        for it in ready { selectedArchivePaths.remove(it.fullPath) }
                    } else {
                        for it in ready { selectedArchivePaths.insert(it.fullPath) }
                    }
                } label: {
                    Label(allReadySelected ? "取消全选" : "全选", systemImage: allReadySelected ? "checkmark.circle.fill" : "circle")
                        .font(.caption.bold())
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Text("② 已清洗 · 待归档 (\(selReadyCount)/\(ready.count))")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button("按各自当前分类批量归档") {
                        Task { await runBatchArchive(ready, fixedCategory: nil) }
                    }
                    Divider()
                    ForEach(inboxCategoryMeta, id: \.id) { opt in
                        Button("全部送入：\(opt.label)") {
                            Task { await runBatchArchive(ready, fixedCategory: opt.id) }
                        }
                    }
                } label: {
                    Label("批量归档", systemImage: "folder.badge.plus")
                        .font(.caption.bold())
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .controlSize(.small)
                .disabled(selReadyCount == 0 || batchOrgRunning || !orgBusyPath.isEmpty)
            }

            ForEach(groups) { grp in
                if activeInboxCategory == "all" {
                    inboxCategoryGroupHeader(grp, isArchiveSection: true)
                }
                ForEach(grp.items) { it in
                    inboxReadyCard(it)
                }
            }
        }
    }

    private func inboxReadyCard(_ it: InboxPlanItem) -> some View {
        let isChecked = selectedArchivePaths.contains(it.fullPath)
        let cat = effectiveCategory(for: it)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    if isChecked { selectedArchivePaths.remove(it.fullPath) }
                    else { selectedArchivePaths.insert(it.fullPath) }
                } label: {
                    Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isChecked ? Color.green : Color.secondary)
                }
                .buttonStyle(.plain)
                Text(it.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                Spacer()
                Text("推荐: \(categoryDisplayLabel(cat))")
                    .font(.caption2.bold())
                    .foregroundStyle(.green)
            }
            Text("\(it.keptFiles.count) 个文件 · \(it.totalSizeText)")
                .font(.caption2)
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Button("手动精调") {
                        cleanPreviewNewName = customRenameMap[it.fullPath] ?? it.suggestedName
                        uncheckedJunkPaths = []
                        manualTrashPaths = []
                        cleanPreviewTarget = it
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    ForEach(inboxCategoryMeta, id: \.id) { opt in
                        if opt.id == cat {
                            Button(opt.label) { Task { await runArchiveItem(it, cat: opt.id) } }
                                .buttonStyle(.borderedProminent)
                                .tint(.green)
                                .controlSize(.small)
                        } else {
                            Button(opt.label) { Task { await runArchiveItem(it, cat: opt.id) } }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                }
            }
            .disabled(batchOrgRunning || !orgBusyPath.isEmpty)
        }
        .padding(12)
        .pmlGlassCard(cornerRadius: 12)
    }

    private func inboxCategoryGroupHeader(_ grp: InboxCategoryGroup, isArchiveSection: Bool) -> some View {
        let selSet = isArchiveSection ? selectedArchivePaths : selectedCleanPaths
        let allSelected = !grp.items.isEmpty && grp.items.allSatisfy { selSet.contains($0.fullPath) }
        return HStack(spacing: 8) {
            Text(grp.label)
                .font(.caption2.bold())
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(categoryBadgeColor(grp.category).opacity(0.18), in: Capsule())
                .foregroundStyle(categoryBadgeColor(grp.category))
            Text(grp.destination)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer()
            Text("\(grp.items.count) 项")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Button(allSelected ? "取消本类" : "选本类") {
                if isArchiveSection {
                    for it in grp.items {
                        if allSelected { selectedArchivePaths.remove(it.fullPath) }
                        else { selectedArchivePaths.insert(it.fullPath) }
                    }
                } else {
                    for it in grp.items {
                        if allSelected { selectedCleanPaths.remove(it.fullPath) }
                        else { selectedCleanPaths.insert(it.fullPath) }
                    }
                }
            }
            .font(.caption2.bold())
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
    }

    private func dirPickerRow(label: String, text: Binding<String>, field: CloudFolderPickerField) -> some View {
        HStack(spacing: 8) {
            TextField(label, text: text)
                .font(.caption)
            Button("选择") {
                folderPickerTarget = CloudFolderPickerTarget(
                    field: field,
                    title: "选择\(label)目录",
                    initialPath: text.wrappedValue.isEmpty ? "/115open" : text.wrappedValue
                )
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
    }

    private func relativePath(_ fullPath: String, root: String) -> String {
        let prefix = root.hasSuffix("/") ? root : "\(root)/"
        if fullPath.hasPrefix(prefix) {
            return String(fullPath.dropFirst(prefix.count))
        }
        return fullPath.split(separator: "/").last.map(String.init) ?? fullPath
    }

    private func computeCleanAfterRows(_ it: InboxPlanItem, flattenAll: Bool = false) -> [(fullPath: String, rel: String, sizeText: String, renamed: Bool, rescued: Bool)] {
        var renameMap: [String: String] = [:]
        for r in (it.fileRenames ?? []) {
            renameMap[r.fullPath] = r.newName
        }
        let flatPrefix: String
        if let src = it.flattenSourceDir, !src.isEmpty {
            flatPrefix = src.hasSuffix("/") ? src : "\(src)/"
        } else {
            flatPrefix = ""
        }

        func mapPath(_ fp: String) -> (String, Bool) {
            var rel = (!flatPrefix.isEmpty && fp.hasPrefix(flatPrefix))
                ? String(fp.dropFirst(flatPrefix.count))
                : relativePath(fp, root: it.fullPath)
            var renamed = false
            var fileName = rel.split(separator: "/").last.map(String.init) ?? rel
            if let nn = renameMap[fp] {
                fileName = nn
                renamed = true
                if let idx = rel.lastIndex(of: "/") {
                    rel = String(rel[...idx]) + nn
                } else {
                    rel = nn
                }
            }
            return (flattenAll ? fileName : rel, renamed)
        }

        var rows: [(String, String, String, Bool, Bool)] = []
        for f in it.keptFiles where !manualTrashPaths.contains(f.fullPath) {
            let (rel, renamed) = mapPath(f.fullPath)
            rows.append((f.fullPath, rel, f.sizeText, renamed, false))
        }
        for f in it.junkFiles where uncheckedJunkPaths.contains(f.fullPath) {
            let (rel, renamed) = mapPath(f.fullPath)
            rows.append((f.fullPath, rel, f.sizeText, renamed, true))
        }
        return rows
    }

    private func loadTrash() async {
        guard let client = model.apiClient else { return }
        trashLoading = true
        trashError = ""
        defer { trashLoading = false }
        do {
            let res = try await client.listInboxTrash()
            trashData = res
            var dirs: [String: String] = [:]
            for g in res.groups { dirs[g.groupPath] = g.suggestedRestoreDir }
            trashRestoreDirs = dirs
        } catch {
            trashError = error.localizedDescription
        }
    }

    private func runRestoreTrash(paths: [String], targetDir: String, busyKey: String) async {
        guard let client = model.apiClient, !paths.isEmpty else { return }
        trashBusyKey = busyKey
        trashError = ""
        defer { trashBusyKey = "" }
        do {
            let res = try await client.restoreInboxTrash(paths: paths, targetDir: targetDir)
            offlineMessage = res.message
            await loadTrash()
            if inboxHasScanned {
                await runStartInboxScan()
            }
        } catch {
            trashError = error.localizedDescription
        }
    }

    private func effectiveCategory(for it: InboxPlanItem) -> String {
        itemCategories[it.fullPath] ?? it.presetCategory ?? it.suggestedCategory
    }

    private var inboxCategoryCounts: [String: Int] {
        var counts: [String: Int] = ["all": inboxItems.count]
        for opt in inboxCategoryMeta { counts[opt.id] = 0 }
        for it in inboxItems {
            let cat = effectiveCategory(for: it)
            counts[cat, default: 0] += 1
        }
        return counts
    }

    private func buildInboxCategoryGroups(_ items: [InboxPlanItem]) -> [InboxCategoryGroup] {
        var buckets: [String: [InboxPlanItem]] = [:]
        for it in items {
            let cat = effectiveCategory(for: it)
            buckets[cat, default: []].append(it)
        }
        var groups: [InboxCategoryGroup] = []
        for opt in inboxCategoryMeta {
            if let list = buckets.removeValue(forKey: opt.id), !list.isEmpty {
                groups.append(InboxCategoryGroup(category: opt.id, label: opt.label, destination: opt.destination, items: list))
            }
        }
        for (cat, list) in buckets.sorted(by: { $0.key < $1.key }) where !list.isEmpty {
            groups.append(InboxCategoryGroup(category: cat, label: categoryDisplayLabel(cat), destination: "按分类归档", items: list))
        }
        return groups
    }

    private func activeCleanJob(for path: String) -> InboxCleanJob? {
        inboxCleanJobs.first { $0.itemPath == path && ($0.status == "running" || $0.status == "queued") }
    }

    private func categoryDestinationLabel(_ cat: String) -> String {
        inboxCategoryMeta.first(where: { $0.id == cat })?.destination ?? "按分类归档"
    }

    private func categoryBadgeColor(_ cat: String) -> Color {
        switch cat {
        case "movie": return .blue
        case "comic": return .pink
        case "gallery": return .purple
        case "creator": return .teal
        case "collection": return .orange
        default: return .accentColor
        }
    }

    private func cleanJobStatusLabel(_ status: String) -> String {
        switch status {
        case "running": return "清洗中"
        case "queued": return "排队中"
        case "done": return "已完成"
        default: return "失败"
        }
    }

    private func cleanJobStatusColor(_ status: String) -> Color {
        switch status {
        case "running": return .blue
        case "queued": return .orange
        case "done": return .green
        default: return .red
        }
    }

    private func cleanJobSubtitle(_ job: InboxCleanJob) -> String {
        if job.status == "running" {
            return "\(job.stage) (\(job.progressDone)/\(job.progressTotal))"
        }
        if job.status == "queued" {
            return job.stage.isEmpty ? "等待服务端串行通道…" : job.stage
        }
        if job.status == "done" {
            return job.message.isEmpty ? "清洗完成" : job.message
        }
        return job.error.isEmpty ? "清洗失败" : job.error
    }

    private func formatRelativeScanTime(_ ts: Int64?) -> String {
        guard let ts, ts > 0 else { return "尚未扫描" }
        let now = Int64(Date().timeIntervalSince1970)
        let diff = max(0, now - ts)
        if diff < 60 { return "刚刚" }
        if diff < 3600 { return "\(diff / 60) 分钟前" }
        if diff < 86400 { return "\(diff / 3600) 小时前" }
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        return df.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
    }

    private func stopOrganizePolling() {
        organizePollTask?.cancel()
        organizePollTask = nil
    }

    private func ensureOrganizePolling(shouldPoll: Bool) {
        if !shouldPoll {
            stopOrganizePolling()
            return
        }
        guard organizePollTask == nil else { return }
        organizePollTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if Task.isCancelled { break }
                await loadInboxOrganizeState(autoScanIfEmpty: false, preserveEdits: true, silent: true)
            }
        }
    }

    @MainActor
    private func applyOrganizeState(_ st: InboxOrganizeState, preserveEdits: Bool) {
        let prevScannedAt = inboxScannedAt
        let wasScanning = inboxScanProgress?.running ?? false
        let prevActiveClean = inboxActiveCleanCount
        let prevMap = Dictionary(uniqueKeysWithValues: inboxItems.map { ($0.fullPath, $0) })

        inboxItems = st.items
        inboxHasScanned = st.hasSnapshot
        inboxScannedAt = st.scannedAt
        inboxScanProgress = st.scan
        inboxCleanJobs = st.cleanJobs
        inboxActiveCleanCount = st.activeCleanCount
        inboxStateLoaded = true

        offlineInboxPath = st.config.inboxPath
        offlineMovieDir = st.config.movieDir
        offlineCreatorPendingDir = st.config.creatorPendingDir ?? ""
        offlineGalleryDir = st.config.galleryPendingDir ?? st.config.galleryDir
        offlineComicDir = st.config.comicPendingDir ?? st.config.comicDir
        offlineCollectionPendingDir = st.config.collectionPendingDir ?? ""

        if let err = st.scan.lastError, !st.scan.running, !err.isEmpty {
            inboxError = err
        }

        let validPaths = Set(st.items.map(\.fullPath))
        if !preserveEdits || (prevScannedAt != nil && st.scannedAt != nil && st.scannedAt != prevScannedAt) {
            selectedCleanPaths = []
            selectedArchivePaths = []
            uncheckedJunkPaths = []
            manualTrashPaths = []
            flattenAllMap = [:]
            var catMap: [String: String] = [:]
            var renMap: [String: String] = [:]
            for it in st.items {
                catMap[it.fullPath] = it.presetCategory ?? it.suggestedCategory
                renMap[it.fullPath] = it.suggestedName
            }
            itemCategories = catMap
            customRenameMap = renMap
        } else {
            var catMap = itemCategories
            var renMap = customRenameMap
            for it in st.items {
                let prev = prevMap[it.fullPath]
                if catMap[it.fullPath] == nil || catMap[it.fullPath] == (prev?.presetCategory ?? prev?.suggestedCategory) {
                    catMap[it.fullPath] = it.presetCategory ?? it.suggestedCategory
                }
                if renMap[it.fullPath] == nil || renMap[it.fullPath] == prev?.suggestedName {
                    renMap[it.fullPath] = it.suggestedName
                }
            }
            itemCategories = catMap
            customRenameMap = renMap
            selectedCleanPaths = selectedCleanPaths.intersection(validPaths)
            selectedArchivePaths = selectedArchivePaths.intersection(validPaths)
        }

        if let cur = cleanPreviewTarget {
            if let updated = st.items.first(where: { $0.fullPath == cur.fullPath }) {
                cleanPreviewTarget = updated
            } else {
                cleanPreviewTarget = nil
            }
        }

        if wasScanning && !st.scan.running && (st.scan.lastError ?? "").isEmpty {
            offlineMessage = "收件箱后台扫描完成，共 \(st.items.count) 项"
        } else if prevActiveClean > 0 && st.activeCleanCount == 0 {
            offlineMessage = "服务端后台清洗队列已全部处理完成"
        }

        ensureOrganizePolling(shouldPoll: st.scan.running || st.activeCleanCount > 0)
    }

    private func loadInboxOrganizeState(
        autoScanIfEmpty: Bool = false,
        preserveEdits: Bool = true,
        silent: Bool = false
    ) async {
        guard let client = model.apiClient else { return }
        if !silent {
            inboxError = ""
        }
        do {
            let st = try await client.getInboxOrganizeState()
            applyOrganizeState(st, preserveEdits: preserveEdits)
            if autoScanIfEmpty && !st.hasSnapshot && !st.scan.running {
                await runStartInboxScan()
            }
        } catch {
            if !silent {
                inboxError = error.localizedDescription
            }
            inboxStateLoaded = true
        }
    }

    private func runStartInboxScan() async {
        guard let client = model.apiClient else { return }
        inboxScanStarting = true
        inboxError = ""
        defer { inboxScanStarting = false }
        do {
            let st = try await client.startInboxScan()
            applyOrganizeState(st, preserveEdits: true)
            offlineMessage = "已启动服务端后台扫描，可随时切换页面"
        } catch {
            inboxError = error.localizedDescription
        }
    }

    private func handleCategoryChange(_ it: InboxPlanItem, newCategory: String) async {
        guard let client = model.apiClient, recomputingCategoryPath.isEmpty else { return }
        recomputingCategoryPath = it.fullPath
        inboxError = ""
        defer { recomputingCategoryPath = "" }
        do {
            let updated = try await client.recomputeInboxItemCategory(itemPath: it.fullPath, category: newCategory)
            if let idx = inboxItems.firstIndex(where: { $0.fullPath == it.fullPath }) {
                inboxItems[idx] = updated
            }
            itemCategories[it.fullPath] = newCategory
            customRenameMap[it.fullPath] = updated.suggestedName
            if newCategory == "comic" {
                flattenAllMap.removeValue(forKey: it.fullPath)
            }
            if cleanPreviewTarget?.fullPath == it.fullPath {
                cleanPreviewTarget = updated
                cleanPreviewNewName = updated.suggestedName
            }
            offlineMessage = "已切换为\(categoryDisplayLabel(newCategory))，清洗方案已重算"
        } catch {
            inboxError = error.localizedDescription
        }
    }

    private func buildCleanRequestDict(
        _ it: InboxPlanItem,
        customName: String? = nil,
        excludedTrash: Set<String> = [],
        flattenAll: Bool? = nil
    ) -> [String: Any] {
        let cat = effectiveCategory(for: it)
        var trashPaths = it.junkFiles.map(\.fullPath).filter { !excludedTrash.contains($0) }
        trashPaths.append(contentsOf: it.keptFiles.map(\.fullPath).filter { manualTrashPaths.contains($0) })
        let trashSet = Set(trashPaths)
        let targetName = (customName ?? customRenameMap[it.fullPath] ?? it.suggestedName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveFlatten = cat != "comic" && (flattenAll ?? flattenAllMap[it.fullPath] ?? false)

        var dict: [String: Any] = [
            "itemPath": it.fullPath,
            "trashPaths": trashPaths,
            "category": cat,
            "archiveAfterClean": archiveAfterClean,
            "flattenAllToRoot": effectiveFlatten,
        ]
        let renames = (it.fileRenames ?? []).filter { !trashSet.contains($0.fullPath) }
        if !renames.isEmpty {
            dict["fileRenames"] = renames.map { ["fullPath": $0.fullPath, "oldName": $0.oldName, "newName": $0.newName] }
        }
        if let src = it.flattenSourceDir, !src.isEmpty { dict["flattenSourceDir"] = src }
        if let wrap = it.flattenWrapperDir, !wrap.isEmpty { dict["flattenWrapperDir"] = wrap }
        if !targetName.isEmpty && targetName != it.name { dict["newName"] = targetName }
        return dict
    }

    private func enqueueSingleClean(
        _ it: InboxPlanItem,
        customName: String? = nil,
        excludedTrash: Set<String> = [],
        flattenAll: Bool = false
    ) async {
        guard let client = model.apiClient else { return }
        orgBusyPath = it.fullPath
        inboxError = ""
        defer { orgBusyPath = "" }
        do {
            let req = buildCleanRequestDict(it, customName: customName, excludedTrash: excludedTrash, flattenAll: flattenAll)
            let st = try await client.enqueueInboxClean(items: [req])
            applyOrganizeState(st, preserveEdits: true)
            selectedCleanPaths.remove(it.fullPath)
            offlineMessage = "已提交「\(it.name)」至服务端后台清洗队列"
        } catch {
            inboxError = error.localizedDescription
        }
    }

    private func runBatchClean(_ pending: [InboxPlanItem]) async {
        guard let client = model.apiClient else { return }
        let targets = pending.filter { selectedCleanPaths.contains($0.fullPath) && activeCleanJob(for: $0.fullPath) == nil }
        guard !targets.isEmpty, !batchOrgRunning else { return }
        batchOrgRunning = true
        inboxError = ""
        defer { batchOrgRunning = false }
        do {
            let requests = targets.map { buildCleanRequestDict($0) }
            let st = try await client.enqueueInboxClean(items: requests)
            applyOrganizeState(st, preserveEdits: true)
            for t in targets { selectedCleanPaths.remove(t.fullPath) }
            offlineMessage = "已将 \(targets.count) 项提交至服务端后台清洗队列"
        } catch {
            inboxError = error.localizedDescription
        }
    }

    private func runClearFinishedCleanJobs() async {
        guard let client = model.apiClient else { return }
        do {
            let st = try await client.clearFinishedInboxCleanJobs()
            applyOrganizeState(st, preserveEdits: true)
        } catch {
            inboxError = error.localizedDescription
        }
    }

    private func loadCleanRules() async {
        guard let client = model.apiClient else { return }
        rulesLoading = true
        rulesError = ""
        defer { rulesLoading = false }
        do {
            cleanRules = try await client.listInboxCleanRules()
        } catch {
            rulesError = error.localizedDescription
        }
    }

    private func saveNewCleanRule() async {
        guard let client = model.apiClient else { return }
        let pattern = ruleFormPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pattern.isEmpty, !rulesSaving else { return }
        rulesSaving = true
        rulesError = ""
        defer { rulesSaving = false }
        do {
            let maxMb = UInt64(ruleFormMaxSizeMb.trimmingCharacters(in: .whitespacesAndNewlines))
            _ = try await client.saveInboxCleanRule(
                ruleType: ruleFormType,
                pattern: pattern,
                replacement: ruleFormType == "rename_strip" ? ruleFormReplacement : "",
                isRegex: ruleFormIsRegex,
                maxSizeMb: (ruleFormType == "junk_delete" && (maxMb ?? 0) > 0) ? maxMb : nil,
                enabled: true,
                note: ruleFormNote.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            ruleFormPattern = ""
            ruleFormReplacement = ""
            ruleFormMaxSizeMb = ""
            ruleFormNote = ""
            ruleFormIsRegex = false
            await loadCleanRules()
            await loadInboxOrganizeState(autoScanIfEmpty: false, preserveEdits: false, silent: true)
        } catch {
            rulesError = error.localizedDescription
        }
    }

    private func toggleCleanRuleEnabled(_ rule: InboxCleanRule) async {
        guard let client = model.apiClient else { return }
        rulesError = ""
        do {
            _ = try await client.saveInboxCleanRule(
                id: rule.id,
                ruleType: rule.ruleType,
                pattern: rule.pattern,
                replacement: rule.replacement,
                isRegex: rule.isRegex,
                maxSizeMb: rule.maxSizeMb,
                enabled: !rule.enabled,
                note: rule.note ?? ""
            )
            await loadCleanRules()
            await loadInboxOrganizeState(autoScanIfEmpty: false, preserveEdits: false, silent: true)
        } catch {
            rulesError = error.localizedDescription
        }
    }

    private func removeCleanRule(_ rule: InboxCleanRule) async {
        guard let client = model.apiClient else { return }
        rulesError = ""
        do {
            try await client.deleteInboxCleanRule(id: rule.id)
            await loadCleanRules()
            await loadInboxOrganizeState(autoScanIfEmpty: false, preserveEdits: false, silent: true)
        } catch {
            rulesError = error.localizedDescription
        }
    }

    private func ruleTypeLabel(_ type: String) -> String {
        switch type {
        case "junk_delete": return "自动删广告"
        case "keep_whitelist": return "保护防误删"
        case "rename_strip": return "去水印/替换"
        case "rename_protect": return "保持原名"
        default: return type
        }
    }

    private func runArchiveItem(_ it: InboxPlanItem, cat: String) async {
        guard let client = model.apiClient else { return }
        orgBusyPath = it.fullPath
        inboxError = ""
        defer { orgBusyPath = "" }
        do {
            _ = try await client.archiveInboxItem(itemPath: it.fullPath, category: cat)
            inboxItems.removeAll { $0.fullPath == it.fullPath }
            selectedArchivePaths.remove(it.fullPath)
        } catch {
            inboxError = error.localizedDescription
        }
    }

    private func categoryDisplayLabel(_ cat: String) -> String {
        switch cat {
        case "movie": return "影视库"
        case "creator": return "创作者"
        case "gallery": return "图集"
        case "comic": return "漫画"
        case "collection": return "合集"
        default: return cat
        }
    }

    private func runBatchArchive(_ ready: [InboxPlanItem], fixedCategory: String?) async {
        let targets = ready.filter { selectedArchivePaths.contains($0.fullPath) }
        guard !targets.isEmpty, !batchOrgRunning else { return }
        batchOrgRunning = true
        inboxError = ""
        defer {
            batchOrgRunning = false
            batchOrgProgress = ""
        }
        var succeeded = 0
        for (i, item) in targets.enumerated() {
            let cat = fixedCategory ?? itemCategories[item.fullPath] ?? item.suggestedCategory
            batchOrgProgress = "正在归档 \(i + 1)/\(targets.count)：\(item.name)"
            await runArchiveItem(item, cat: cat)
            if inboxError.isEmpty { succeeded += 1 }
        }
        offlineMessage = "批量归档完成：\(succeeded)/\(targets.count) 项"
    }

    private func loadCloudStatus(page: Int, append: Bool = false) async {
        guard let client = model.apiClient else { return }
        if append {
            guard !cloudLoadingMore && !cloudLoading else { return }
            cloudLoadingMore = true
        } else {
            cloudLoading = true
        }
        cloudError = ""
        defer {
            cloudLoading = false
            cloudLoadingMore = false
        }
        do {
            let res = try await client.getOfflineCloudStatus(page: page)
            cloudStatus = res
            cloudPage = res.page
            cloudPageCount = max(1, res.pageCount)
            if append {
                var seen = Set(cloudItems.map(\.id))
                for item in res.items where !seen.contains(item.id) {
                    seen.insert(item.id)
                    cloudItems.append(item)
                }
            } else {
                cloudItems = res.items
            }
        } catch {
            cloudError = error.localizedDescription
        }
    }

    private func effectiveOfflineSubmitDir() -> String? {
        let configured = savedConfiguredInboxPath.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let current = offlineInboxPath.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !current.isEmpty && current != configured {
            return offlineInboxPath.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private func submitManualBatch() async {
        guard let client = model.apiClient else { return }
        offlineBusyKey = "manual"
        offlineError = ""
        offlineMessage = ""
        defer { offlineBusyKey = "" }
        do {
            let res = try await client.submitOfflineMagnetsBatch(
                urlsText: offlineManualMagnet,
                targetDir: effectiveOfflineSubmitDir(),
                category: manualOfflineCategory.rawValue
            )
            batchResult = res
            offlineMessage = "批量提交完成（\(manualOfflineCategory.title)）：成功 \(res.succeeded) 条，失败 \(res.failed) 条"
            if res.failed == 0 { offlineManualMagnet = "" }
            await loadCloudStatus(page: 1)
        } catch {
            offlineError = error.localizedDescription
        }
    }

    private func loadOfflineState() async {
        guard let client = model.apiClient else { return }
        if let cfg = try? await client.getOfflineDownloadConfig() {
            offlineInboxPath = cfg.inboxPath
            savedConfiguredInboxPath = cfg.inboxPath
            offlineMovieDir = cfg.movieDir
            offlineCreatorPendingDir = cfg.creatorPendingDir ?? ""
            offlineComicDir = cfg.comicPendingDir ?? cfg.comicDir
            offlineGalleryDir = cfg.galleryPendingDir ?? cfg.galleryDir
            offlineCollectionPendingDir = cfg.collectionPendingDir ?? ""
        }
        await offlineStore.ensureLoaded(client: client, force: true)
        if let list = try? await client.listOfflineDownloadTasks(limit: 30) {
            offlineTasks = list
            offlinedHashes = Set(list.flatMap { [$0.infoHash.lowercased(), $0.magnet.lowercased()] }.filter { !$0.isEmpty })
        }
    }

    private func saveInboxPath() async {
        guard let client = model.apiClient else { return }
        offlineError = ""
        do {
            let cfg = try await client.saveOfflineDownloadConfig(
                inboxPath: offlineInboxPath,
                movieDir: offlineMovieDir,
                comicDir: offlineComicDir,
                galleryDir: offlineGalleryDir,
                creatorPendingDir: offlineCreatorPendingDir,
                galleryPendingDir: offlineGalleryDir,
                comicPendingDir: offlineComicDir,
                collectionPendingDir: offlineCollectionPendingDir
            )
            offlineInboxPath = cfg.inboxPath
            savedConfiguredInboxPath = cfg.inboxPath
            offlineMovieDir = cfg.movieDir
            offlineCreatorPendingDir = cfg.creatorPendingDir ?? ""
            offlineComicDir = cfg.comicPendingDir ?? cfg.comicDir
            offlineGalleryDir = cfg.galleryPendingDir ?? cfg.galleryDir
            offlineCollectionPendingDir = cfg.collectionPendingDir ?? ""
            offlineMessage = "目录已保存"
        } catch {
            offlineError = error.localizedDescription
        }
    }

    private func submitOffline(magnet: String, title: String?, key: String, category: String? = nil) async {
        guard let client = model.apiClient else { return }
        let clean = magnet.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        offlineBusyKey = key
        offlineError = ""
        offlineMessage = ""
        defer { offlineBusyKey = "" }
        do {
            let task = try await client.submitOfflineMagnet(
                magnet: clean,
                title: title,
                targetDir: effectiveOfflineSubmitDir(),
                category: category
            )
            offlineTasks.insert(task, at: 0)
            if !task.infoHash.isEmpty { offlinedHashes.insert(task.infoHash.lowercased()) }
            offlinedHashes.insert(clean.lowercased())
            offlineStore.markOfflined(magnet: clean, infoHash: task.infoHash)
            offlineMessage = "已离线到 \(task.targetDir)"
            if key == "manual" {
                offlineManualMagnet = ""
                offlineManualTitle = ""
            }
        } catch {
            offlineError = error.localizedDescription
            showOfflineSheet = true
        }
    }

    private func trackerColor(_ source: String) -> Color {
        switch source {
        case "bt4g": return .purple
        case "dmhy": return .teal
        case "tpb": return .orange
        case "nyaa": return .green
        case "sukebei": return .pink
        case "javbus": return .indigo
        case "btdig": return .cyan
        default: return .blue
        }
    }

    private func saveHistory(_ term: String) {
        let updated = [term] + historyList.filter { $0 != term }
        historyRaw = updated.prefix(12).joined(separator: "\n")
    }

    private func runSearch() async {
        guard let client = model.apiClient else { return }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        saveHistory(q)
        searchGen += 1
        let gen = searchGen
        errorMsg = ""
        javDetail = nil
        javMagnets = []
        activeSourceId = ""
        let apiCat = category == "jav" ? "adult" : category
        let targets = activeSources
        buckets = targets.map { MagnetSourceBucket(id: $0.id, label: $0.label) }

        for src in targets {
            Task {
                do {
                    let res = try await client.searchAllMagnets(
                        query: q,
                        category: apiCat,
                        sort: sort,
                        sources: [src.id],
                        limit: 60
                    )
                    await MainActor.run {
                        guard gen == searchGen else { return }
                        if let idx = buckets.firstIndex(where: { $0.id == src.id }) {
                            let st = res.sourceStats.first
                            buckets[idx].loading = false
                            buckets[idx].ok = st?.ok ?? true
                            buckets[idx].count = res.items.count
                            buckets[idx].elapsedMs = Int64(st?.elapsedMs ?? 0)
                            buckets[idx].error = st?.error ?? ""
                            buckets[idx].items = res.items
                        }
                        if activeSourceId.isEmpty && !res.items.isEmpty {
                            activeSourceId = src.id
                        } else if activeSourceId.isEmpty && buckets.allSatisfy({ !$0.loading }) {
                            activeSourceId = buckets.first?.id ?? ""
                        }
                    }
                } catch {
                    await MainActor.run {
                        guard gen == searchGen else { return }
                        if let idx = buckets.firstIndex(where: { $0.id == src.id }) {
                            buckets[idx].loading = false
                            buckets[idx].ok = false
                            buckets[idx].error = error.localizedDescription
                        }
                        if activeSourceId.isEmpty && buckets.allSatisfy({ !$0.loading }) {
                            activeSourceId = buckets.first?.id ?? ""
                        }
                    }
                }
            }
        }
    }
}


private enum CloudFolderPickerField: String {
    case inbox, movie, creator, gallery, comic, collection
}

private struct InboxCategoryGroup: Identifiable {
    let category: String
    let label: String
    let destination: String
    let items: [InboxPlanItem]
    var id: String { category }
}

private struct CloudFolderPickerTarget: Identifiable {
    let field: CloudFolderPickerField
    let title: String
    let initialPath: String
    var id: String { field.rawValue }
}
