import SwiftUI
import UIKit

/// 影视库独立「搜番号」Tab 页：全网检索番号 + 最近搜索历史 + 点击进入完整详情页（含剧照与磁力）
struct OnlineMovieSearchTabView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var presetQuery: String
    var onPlayAsset: ((String, String) -> Void)? = nil
    var onFilterActor: ((String) -> Void)? = nil

    @State private var query = ""
    @State private var history: [String] = []
    @State private var results: [PerformerRecentRelease] = []
    @State private var activeSource = "ALL"
    @State private var loading = false
    @State private var searchedOnce = false
    @State private var errorMessage: String?
    @State private var selectedRelease: PerformerRecentRelease?

    private let historyKey = "pml.onlineMovieSearchHistory"

    private var sourceStats: [(source: String, count: Int)] {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for item in results {
            let key = item.source.isEmpty ? "其他" : item.source
            if counts[key] == nil { order.append(key) }
            counts[key, default: 0] += 1
        }
        return order.map { ($0, counts[$0] ?? 0) }
    }

    private var visibleResults: [PerformerRecentRelease] {
        if activeSource == "ALL" { return results }
        return results.filter { ($0.source.isEmpty ? "其他" : $0.source) == activeSource }
    }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            if !history.isEmpty {
                historyStrip
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
            }

            if loading {
                ProgressView("正在全网检索番号…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if results.isEmpty {
                ContentUnavailableView(
                    searchedOnce ? "未找到线上作品" : "输入番号全网检索",
                    systemImage: searchedOnce ? "magnifyingglass" : "globe",
                    description: Text(searchedOnce ? "请检查番号拼写，或点击刷新按钮重试。" : "点击结果卡片可查看高清封面、演员、片厂、剧照与可用磁力链接。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if sourceStats.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            sourcePill("全部 (\(results.count))", active: activeSource == "ALL") {
                                activeSource = "ALL"
                            }
                            ForEach(sourceStats, id: \.source) { stat in
                                sourcePill("\(stat.source) (\(stat.count))", active: activeSource == stat.source) {
                                    activeSource = stat.source
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                    }
                    .padding(.bottom, 6)
                }

                ScrollView {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        ForEach(visibleResults, id: \.id) { item in
                            Button {
                                selectedRelease = item
                            } label: {
                                resultCard(item)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(14)
                }
            }
        }
        .onAppear {
            loadHistory()
            consumePresetIfNeeded()
        }
        .onChange(of: presetQuery) { _, _ in
            consumePresetIfNeeded()
        }
        .sheet(item: $selectedRelease) { release in
            OnlineMovieDetailSheet(
                release: release,
                onPlayAsset: { assetId, title in
                    selectedRelease = nil
                    onPlayAsset?(assetId, title)
                },
                onFilterActor: { actorName in
                    selectedRelease = nil
                    onFilterActor?(actorName)
                }
            )
            .environmentObject(model)
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.subheadline)
                TextField("输入番号，例如 SSIS-123 / FC2-4833053", text: $query)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { Task { await runSearch(forceRefresh: false) } }
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            Button {
                Task { await runSearch(forceRefresh: false) }
            } label: {
                Text("搜索")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(.purple)
            .disabled(loading || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if searchedOnce {
                Button {
                    Task { await runSearch(forceRefresh: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .disabled(loading)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var historyStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                ForEach(history, id: \.self) { term in
                    Button {
                        query = term
                        Task { await runSearch(forceRefresh: false) }
                    } label: {
                        Text(term)
                            .font(.caption)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.quaternary.opacity(0.5), in: Capsule())
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)
                }
                Button("清空") {
                    history = []
                    UserDefaults.standard.removeObject(forKey: historyKey)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
        }
        .padding(.bottom, 6)
    }

    private func resultCard(_ item: PerformerRecentRelease) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Color.black.opacity(0.88)
                if let raw = item.coverUrl, !raw.isEmpty,
                   let url = model.proxyScraperImageURL(rawUrl: raw) {
                    CachedImageView(url: url, contentMode: .fit, minHeight: 104, maxPixel: 640)
                } else {
                    Image(systemName: "film")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            }
            .overlay(alignment: .topLeading) {
                HStack {
                    Text(item.number)
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(.white)
                    Spacer()
                    Text(item.inLibrary ? "已入库" : "看详情")
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background((item.inLibrary ? Color.green : Color.purple).opacity(0.88), in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(.white)
                }
                .padding(6)
            }
            .aspectRatio(3 / 2, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            Text(item.title.isEmpty ? item.number : item.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            HStack {
                Text(item.releaseDate ?? "未知日期")
                Spacer()
                Text(item.source)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    private func consumePresetIfNeeded() {
        let trimmed = presetQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        presetQuery = ""
        query = trimmed
        Task { await runSearch(forceRefresh: false) }
    }

    private func loadHistory() {
        history = UserDefaults.standard.stringArray(forKey: historyKey) ?? []
    }

    private func saveHistory(_ term: String) {
        let clean = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var next = history.filter { $0.caseInsensitiveCompare(clean) != .orderedSame }
        next.insert(clean, at: 0)
        history = Array(next.prefix(10))
        UserDefaults.standard.set(history, forKey: historyKey)
    }

    private func sourcePill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(active ? Color.purple : Color.secondary.opacity(0.14), in: Capsule())
                .foregroundStyle(active ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private func runSearch(forceRefresh: Bool) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let client = model.apiClient else { return }
        activeSource = "ALL"
        loading = true
        searchedOnce = true
        errorMessage = nil
        saveHistory(trimmed)
        do {
            results = try await client.searchOnlineMovies(query: trimmed, forceRefresh: forceRefresh)
        } catch {
            errorMessage = error.localizedDescription
            results = []
        }
        loading = false
    }
}

/// 线上作品完整详情页：高清封面 + 演员/片厂/标签 + 剧照画廊（可大图滑动）+ 内嵌磁力列表
struct OnlineMovieDetailSheet: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var copiedStore = CopiedMagnetsStore.shared
    @ObservedObject private var offlineStore = OfflineHistoryStore.shared
    @Environment(\.dismiss) private var dismiss

    let release: PerformerRecentRelease
    var onPlayAsset: ((String, String) -> Void)? = nil
    var onFilterActor: ((String) -> Void)? = nil

    @State private var detail: MovieMetadata?
    @State private var detailLoading = true
    @State private var detailError: String?

    @State private var magnets: [MovieMagnetItem] = []
    @State private var magnetsLoading = true
    @State private var magnetsError: String?
    @State private var magnetTab = 0
    @State private var aggMagnets: [UniversalMagnetItem] = []
    @State private var aggLoading = false
    @State private var aggLoaded = false
    @State private var aggError: String?
    @State private var filesTarget: MagnetFilesSheetTarget?

    @State private var copiedMagnet: String?
    @State private var copyToast: String?
    @State private var activeFullScreen: OnlineDetailFullScreen?
    @State private var resolvingPlayback = false
    @State private var playbackErrorText: String?
    @State private var previewModeSheet: OnlinePreviewMode?
    @State private var commentsOpen = false
    @State private var commentsLoading = false
    @State private var commentsData: MovieCommentsResult?
    @State private var commentsError: String?
    @State private var translatingTitle = false
    @State private var editingTranslation = false
    @State private var draftTranslatedTitle = ""
    @State private var showAllTags = false

    private enum OnlineDetailFullScreen: Identifiable {
        case sample(Int)
        case player(PreviewItem)

        var id: String {
            switch self {
            case .sample(let idx): return "sample-\(idx)"
            case .player(let item): return "player-\(item.id)"
            }
        }
    }

    private var displayNumber: String { detail?.number ?? release.number }
    private var displayTitle: String {
        let t = detail?.title ?? release.title
        return t.isEmpty ? release.number : t
    }
    private var displayCover: String? { detail?.coverUrl ?? release.coverUrl }
    private var displayDate: String? { detail?.releaseDate ?? release.releaseDate }
    private var isInLibrary: Bool { release.inLibrary || (detail?.assetId != nil) }
    private var samples: [String] { detail?.sampleImages ?? [] }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        coverSection
                        headerInfoSection
                        actionButtonsSection
                        metadataFactsSection
                        actorsAndGenresSection
                        samplesSection
                        magnetsSection
                        commentsSection
                    }
                    .padding(16)
                }

                if let copyToast {
                    Text(copyToast)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.top, 10)
                        .transition(.opacity)
                }
            }
            .navigationTitle(displayNumber)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                await offlineStore.ensureLoaded(client: model.apiClient)
                async let metaTask: Void = loadDetail()
                async let magnetTask: Void = loadMagnets(forceRefresh: false)
                _ = await (metaTask, magnetTask)
            }
            .fullScreenCover(item: $activeFullScreen) { modal in
                switch modal {
                case .sample(let idx):
                    OnlineSampleGalleryViewer(
                        urls: samples.compactMap { model.proxyScraperImageURL(rawUrl: $0) },
                        initialIndex: idx
                    )
                case .player(let item):
                    GestureVideoPlayerSheet(
                        url: item.url,
                        title: item.title,
                        assetId: item.assetId,
                        startAt: item.startAt,
                        fallbackURL: item.fallbackURL,
                        sourceLabel: item.sourceLabel,
                        remotePath: item.remotePath
                    )
                    .id(item.id)
                    .environmentObject(model)
                }
            }
            .alert("无法播放视频", isPresented: Binding(
                get: { playbackErrorText != nil },
                set: { if !$0 { playbackErrorText = nil } }
            )) {
                Button("知道了", role: .cancel) { playbackErrorText = nil }
            } message: {
                Text(playbackErrorText ?? "")
            }
            .sheet(item: $filesTarget) { target in
                MagnetFilesSheetView(target: target).environmentObject(model)
            }
            .sheet(item: $previewModeSheet) { mode in
                OnlinePreviewPlayerSheet(
                    mode: mode,
                    number: displayNumber,
                    title: detail?.translatedTitle ?? displayTitle,
                    coverUrl: displayCover
                )
                .environmentObject(model)
            }
        }
    }

    private var coverSection: some View {
        ZStack {
            Color.black
            if let raw = displayCover, !raw.isEmpty,
               let url = model.proxyScraperImageURL(rawUrl: raw) {
                CachedImageView(url: url, contentMode: .fit, minHeight: 200, maxPixel: 1200)
            } else {
                Image(systemName: "film")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
            }
        }
        .aspectRatio(3 / 2, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.28), radius: 8, x: 0, y: 4)
    }

    private var headerInfoSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    UIPasteboard.general.string = displayNumber
                    showToast("已复制番号 \(displayNumber)")
                } label: {
                    HStack(spacing: 4) {
                        Text(displayNumber).font(.caption.bold())
                        Image(systemName: "doc.on.doc").font(.system(size: 9))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(LinearGradient(colors: [.purple, .pink], startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Text(isInLibrary ? "已在本地库" : "线上资源")
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background((isInLibrary ? Color.green : Color.purple).opacity(0.18), in: Capsule())
                    .foregroundStyle(isInLibrary ? .green : .purple)

                if let date = displayDate, !date.isEmpty {
                    Text(date)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let dur = detail?.durationMinutes, dur > 0 {
                    Text("\(dur) 分钟")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Text(detail?.translatedTitle?.isEmpty == false ? detail!.translatedTitle! : displayTitle)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)

            if let tr = detail?.translatedTitle, !tr.isEmpty, tr != displayTitle {
                Text(displayTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if editingTranslation {
                HStack(spacing: 6) {
                    TextField("输入自定义中文译名…", text: $draftTranslatedTitle)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                    Button("保存") {
                        Task { await translateCurrentTitle(manual: draftTranslatedTitle) }
                    }
                    .font(.caption.bold())
                    .buttonStyle(.borderedProminent)
                    .tint(.purple)
                    .disabled(translatingTitle)
                    Button("取消") { editingTranslation = false }
                        .font(.caption)
                        .buttonStyle(.bordered)
                }
            }

            if detailLoading {
                HStack(spacing: 6) {
                    ProgressView().scaleEffect(0.75)
                    Text("正在补全演员、片厂与剧照…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if let detailError {
                Text("详细元数据未完全拉取：\(detailError)")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder
    private var actionButtonsSection: some View {
        VStack(spacing: 8) {
            if let assetId = detail?.assetId, !assetId.isEmpty {
                Button {
                    Task { await playLocally(assetId: assetId, title: detail?.translatedTitle ?? displayTitle) }
                } label: {
                    HStack(spacing: 6) {
                        if resolvingPlayback {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "play.fill")
                        }
                        Text(resolvingPlayback ? "正在解析播放地址…" : "立即播放本地视频")
                    }
                    .font(.subheadline.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
                .disabled(resolvingPlayback)
            }

            HStack(spacing: 8) {
                Button {
                    previewModeSheet = .trailer
                } label: {
                    Label("预告片", systemImage: "film")
                        .font(.caption.bold())
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button {
                    previewModeSheet = .stream
                } label: {
                    Label("在线预览", systemImage: "play.tv")
                        .font(.caption.bold())
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.green)

                Menu {
                    Button {
                        Task { await translateCurrentTitle(manual: nil) }
                    } label: {
                        Label("翻译标题", systemImage: "character.book.closed")
                    }
                    Button {
                        draftTranslatedTitle = detail?.translatedTitle ?? displayTitle
                        editingTranslation.toggle()
                    } label: {
                        Label("编辑中文译名", systemImage: "pencil")
                    }
                } label: {
                    Label("更多", systemImage: "ellipsis.circle")
                        .font(.caption.bold())
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private func playLocally(assetId: String, title: String) async {
        guard !resolvingPlayback else { return }
        resolvingPlayback = true
        defer { resolvingPlayback = false }
        guard let source = await model.playbackSource(assetId: assetId, remotePath: nil) else {
            playbackErrorText = model.playbackError ?? "无法解析视频直链，请检查服务器或 AList 配置"
            return
        }
        activeFullScreen = .player(PreviewItem(
            url: source.url,
            isVideo: true,
            assetId: assetId,
            title: title,
            fallbackURL: source.fallbackURL,
            sourceLabel: source.label,
            remotePath: nil
        ))
    }

    @ViewBuilder
    private var metadataFactsSection: some View {
        if let d = detail {
            let pairs: [(String, String)] = [
                ("片厂", d.maker ?? ""),
                ("发行商", d.label ?? ""),
                ("导演", d.director ?? ""),
                ("系列", d.series ?? ""),
            ].filter { !$0.1.isEmpty }
            if !pairs.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(pairs, id: \.0) { label, value in
                            HStack(spacing: 4) {
                                Text(label).font(.caption2).foregroundStyle(.secondary)
                                Text(value).font(.caption2.weight(.semibold)).lineLimit(1)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(.quaternary.opacity(0.25), in: Capsule())
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var actorsAndGenresSection: some View {
        if let actors = detail?.actors, !actors.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("参演演员")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(actors, id: \.self) { actor in
                            Button {
                                onFilterActor?(actor)
                            } label: {
                                Label(actor, systemImage: "person.fill")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Color.purple.opacity(0.16), in: Capsule())
                                    .foregroundStyle(.purple)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }

        if let tags = detail?.tags, !tags.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("题材标签")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(tags, id: \.self) { tag in
                            Text(tag)
                                .font(.caption2)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(.quaternary.opacity(0.4), in: Capsule())
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var samplesSection: some View {
        if !samples.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("剧照预览（\(samples.count) 张 · 点击放大）")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(Array(samples.enumerated()), id: \.offset) { idx, raw in
                            Button {
                                activeFullScreen = .sample(idx)
                            } label: {
                                ZStack {
                                    Color.black.opacity(0.85)
                                    if let url = model.proxyScraperImageURL(rawUrl: raw) {
                                        CachedImageView(url: url, contentMode: .fill, minHeight: 96, maxPixel: 540)
                                    }
                                }
                                .frame(width: 144, height: 96)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var magnetsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("磁力资源", systemImage: "link")
                    .font(.subheadline.bold())
                Spacer()
                Button {
                    if magnetTab == 0 {
                        Task { await loadMagnets(forceRefresh: true) }
                    } else {
                        Task { await loadAggregatedMagnets() }
                    }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                }
                .disabled(magnetTab == 0 ? magnetsLoading : aggLoading)
            }

            Picker("磁力模式", selection: $magnetTab) {
                Text("番号磁力\(magnetsLoading ? "" : " (\(magnets.count))")").tag(0)
                Text("聚合搜索\(aggLoaded ? " (\(aggMagnets.count))" : "")").tag(1)
            }
            .pickerStyle(.segmented)
            .onChange(of: magnetTab) { _, newVal in
                if newVal == 1 && !aggLoaded && !aggLoading {
                    Task { await loadAggregatedMagnets() }
                }
            }

            if magnetTab == 0 {
                if let magnetsError {
                    Label(magnetsError, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if magnetsLoading {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在检索可用磁力链接…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                } else if magnets.isEmpty {
                    Text("暂未找到该番号的公开磁力链接")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: 10))
                } else {
                    ForEach(magnets) { item in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(item.title)
                                .font(.caption.weight(.semibold))
                                .lineLimit(3)
                            HStack(spacing: 6) {
                                ForEach(item.tags, id: \.self) { tag in
                                    Text(tag)
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(
                                            (tag.contains("字幕") ? Color.pink : (tag.contains("高清") ? Color.blue : Color.secondary)).opacity(0.18),
                                            in: Capsule()
                                        )
                                        .foregroundStyle(tag.contains("字幕") ? .pink : (tag.contains("高清") ? .blue : .secondary))
                                }
                                if let size = item.size, !size.isEmpty {
                                    Text(size).font(.caption2).foregroundStyle(.secondary)
                                }
                                if let seeders = item.seeders {
                                    Text("做种 \(seeders)").font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(item.source).font(.caption2).foregroundStyle(.tertiary)
                            }
                            HStack(spacing: 8) {
                                let isOff = offlineStore.isOfflined(item.magnet)
                                Button {
                                    Task { await submitOffline(magnet: item.magnet, title: item.title) }
                                } label: {
                                    if offlineStore.busyKey == OfflineHistoryStore.cleanURL(item.magnet).lowercased() {
                                        ProgressView().scaleEffect(0.75)
                                    } else {
                                        Label(isOff ? "已离线" : "离线", systemImage: isOff ? "checkmark.icloud.fill" : "icloud.and.arrow.down")
                                            .font(.caption.bold())
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(isOff ? .green : .blue)
                                .controlSize(.small)
                                .disabled(!offlineStore.busyKey.isEmpty)

                                Button {
                                    filesTarget = MagnetFilesSheetTarget(infoHash: extractMagnetHash(item.magnet), title: item.title)
                                } label: {
                                    Label("文件", systemImage: "folder")
                                        .font(.caption.bold())
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button {
                                    UIPasteboard.general.string = item.magnet
                                    copiedMagnet = item.magnet
                                    copiedStore.markCopied(item.magnet)
                                    showToast("已复制磁力链接")
                                } label: {
                                    Label(copiedStore.isCopied(item.magnet) ? "已复制" : "复制", systemImage: copiedStore.isCopied(item.magnet) ? "checkmark" : "doc.on.doc")
                                        .font(.caption.bold())
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(copiedStore.isCopied(item.magnet) ? .green : .purple)
                                .controlSize(.small)
                            }
                        }
                        .padding(12)
                        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            } else {
                if let aggError {
                    Label(aggError, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if aggLoading {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在并发检索全网 6 源磁力…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                } else if aggMagnets.isEmpty {
                    Text("全网聚合暂未找到与「\(release.number)」相关的磁力")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: 10))
                } else {
                    ForEach(Array(aggMagnets.enumerated()), id: \.offset) { _, item in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(item.title)
                                .font(.caption.weight(.semibold))
                                .lineLimit(3)
                            HStack(spacing: 6) {
                                Text(item.source)
                                    .font(.system(size: 10, weight: .bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.blue.opacity(0.16), in: Capsule())
                                    .foregroundStyle(.blue)
                                Text(item.sizeText).font(.caption2).foregroundStyle(.secondary)
                                Text("做种 \(item.seeders)").font(.caption2).foregroundStyle(.green)
                                Spacer()
                                if !item.pubDate.isEmpty {
                                    Text(item.pubDate).font(.caption2).foregroundStyle(.tertiary)
                                }
                            }
                            HStack(spacing: 8) {
                                let isOff = offlineStore.isOfflined(item.magnet)
                                Button {
                                    Task { await submitOffline(magnet: item.magnet, title: item.title) }
                                } label: {
                                    if offlineStore.busyKey == OfflineHistoryStore.cleanURL(item.magnet).lowercased() {
                                        ProgressView().scaleEffect(0.75)
                                    } else {
                                        Label(isOff ? "已离线" : "离线", systemImage: isOff ? "checkmark.icloud.fill" : "icloud.and.arrow.down")
                                            .font(.caption.bold())
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(isOff ? .green : .blue)
                                .controlSize(.small)
                                .disabled(!offlineStore.busyKey.isEmpty)

                                Button {
                                    filesTarget = MagnetFilesSheetTarget(infoHash: item.infoHash, title: item.title)
                                } label: {
                                    Label("文件", systemImage: "folder")
                                        .font(.caption.bold())
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button {
                                    UIPasteboard.general.string = item.magnet
                                    copiedMagnet = item.magnet
                                    copiedStore.markCopied(item.magnet)
                                    showToast("已复制磁力链接")
                                } label: {
                                    Label(copiedStore.isCopied(item.magnet) ? "已复制" : "复制", systemImage: copiedStore.isCopied(item.magnet) ? "checkmark" : "doc.on.doc")
                                        .font(.caption.bold())
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(copiedStore.isCopied(item.magnet) ? .green : .purple)
                                .controlSize(.small)
                            }
                        }
                        .padding(12)
                        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
        }
    }

    private func extractMagnetHash(_ magnet: String) -> String {
        if let range = magnet.range(of: "btih:", options: .caseInsensitive) {
            let tail = magnet[range.upperBound...]
            let hash = tail.prefix { $0 != "&" }
            return String(hash)
        }
        return magnet
    }

    private func loadAggregatedMagnets() async {
        guard let client = model.apiClient else { return }
        aggLoading = true
        aggError = nil
        do {
            let resp = try await client.searchAllMagnets(query: release.number, category: "all", sort: "seeders")
            aggMagnets = resp.items
            aggLoaded = true
        } catch {
            aggError = error.localizedDescription
        }
        aggLoading = false
    }

    private func showToast(_ text: String) {
        copyToast = text
        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if copyToast == text { copyToast = nil }
        }
    }

    private func loadDetail() async {
        guard let client = model.apiClient else { detailLoading = false; return }
        detailLoading = true
        detailError = nil
        do {
            detail = try await client.getOnlineMovieDetail(number: release.number)
        } catch {
            detailError = error.localizedDescription
        }
        detailLoading = false
    }

    private func loadMagnets(forceRefresh: Bool) async {
        guard let client = model.apiClient else { magnetsLoading = false; return }
        magnetsLoading = true
        magnetsError = nil
        do {
            magnets = try await client.getMovieMagnets(number: release.number, detailUrl: release.detailUrl, forceRefresh: forceRefresh)
        } catch {
            magnetsError = error.localizedDescription
        }
        magnetsLoading = false
    }

    private var commentsSection: some View {
        DisclosureGroup(isExpanded: Binding(
            get: { commentsOpen },
            set: { next in
                commentsOpen = next
                if next && commentsData == nil && !commentsLoading {
                    Task { await loadComments(forceRefresh: false) }
                }
            }
        )) {
            VStack(alignment: .leading, spacing: 8) {
                if commentsLoading {
                    HStack(spacing: 6) {
                        ProgressView().scaleEffect(0.8)
                        Text("正在按需拉取 JavDB 短评…").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                } else if let err = commentsError {
                    Text(err).font(.caption).foregroundStyle(.orange)
                } else if commentsData?.geoBlocked == true {
                    Text("当前网络被 JavDB 风控拦截，暂无法读取评论。").font(.caption).foregroundStyle(.orange)
                } else if commentsData?.items.isEmpty ?? true {
                    Text("暂未找到该番号的公开短评。").font(.caption).foregroundStyle(.secondary)
                } else if let items = commentsData?.items {
                    ForEach(items) { c in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(c.author.isEmpty ? "匿名用户" : c.author).font(.caption.bold())
                                if let s = c.score, !s.isEmpty {
                                    Text("★ \(s)").font(.caption2.bold()).foregroundStyle(.orange)
                                }
                                Spacer()
                                if let d = c.date, !d.isEmpty {
                                    Text(d).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            Text(c.text).font(.caption).foregroundStyle(.primary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            .padding(.top, 6)
        } label: {
            HStack {
                Label("JavDB 评论区", systemImage: "text.bubble")
                    .font(.subheadline.bold())
                if let total = commentsData?.total {
                    Text("(\(total))").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: 12))
    }

    private func loadComments(forceRefresh: Bool) async {
        guard let client = model.apiClient else { return }
        commentsLoading = true
        commentsError = nil
        do {
            let res = try await client.getMovieComments(number: displayNumber, forceRefresh: forceRefresh)
            commentsData = res
            commentsError = res.error
        } catch {
            commentsError = error.localizedDescription
        }
        commentsLoading = false
    }

    private func submitOffline(magnet: String, title: String?) async {
        guard let client = model.apiClient, offlineStore.busyKey.isEmpty else { return }
        do {
            let task = try await offlineStore.submit(
                client: client,
                magnet: magnet,
                title: title,
                category: "movie"
            )
            showToast("已加入离线下载：\(task.targetDir)")
        } catch {
            showToast("离线失败：\(error.localizedDescription)")
        }
    }

    private func translateCurrentTitle(manual: String?) async {
        guard let client = model.apiClient, !translatingTitle else { return }
        translatingTitle = true
        defer { translatingTitle = false }
        do {
            let save = detail?.assetId != nil
            let res = try await client.translateMovieTitle(number: displayNumber, title: displayTitle, manualTitle: manual, saveToDb: save)
            if let d = detail {
                detail = MovieMetadata(
                    number: d.number,
                    assetId: d.assetId,
                    title: d.title,
                    originalTitle: d.originalTitle,
                    actors: d.actors,
                    maker: d.maker,
                    label: d.label,
                    series: d.series,
                    director: d.director,
                    releaseDate: d.releaseDate,
                    durationMinutes: d.durationMinutes,
                    coverUrl: d.coverUrl,
                    sampleImages: d.sampleImages,
                    tags: d.tags,
                    source: d.source,
                    updatedAt: d.updatedAt,
                    translatedTitle: res.translatedTitle
                )
            } else {
                detail = MovieMetadata(
                    number: displayNumber,
                    title: displayTitle,
                    translatedTitle: res.translatedTitle
                )
            }
            editingTranslation = false
        } catch {
            showToast("翻译失败：\(error.localizedDescription)")
        }
    }
}

private struct OnlineSampleGalleryViewer: View {
    let urls: [URL]
    @State private var index: Int
    @Environment(\.dismiss) private var dismiss

    init(urls: [URL], initialIndex: Int) {
        self.urls = urls
        _index = State(initialValue: min(max(0, initialIndex), max(0, urls.count - 1)))
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            if !urls.isEmpty {
                TabView(selection: $index) {
                    ForEach(Array(urls.enumerated()), id: \.offset) { idx, url in
                        CachedImageView(url: url, contentMode: .fit, minHeight: 240, maxPixel: 2048)
                            .tag(idx)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .automatic))
            }

            HStack {
                Text("\(index + 1) / \(urls.count)")
                    .font(.caption.bold())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.6), in: Capsule())
                    .foregroundStyle(.white)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(.white.opacity(0.88))
                }
            }
            .padding(20)
        }
    }
}
