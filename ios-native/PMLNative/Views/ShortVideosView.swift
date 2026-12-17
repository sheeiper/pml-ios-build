import AVFoundation
import AVKit
import SwiftUI
import UIKit

private enum ShortsScope: String, CaseIterable, Identifiable {
    case all
    case unwatched
    case favorites

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "全部"
        case .unwatched: return "未看"
        case .favorites: return "收藏"
        }
    }
}

private enum ShortsDuration: Int, CaseIterable, Identifiable {
    case all = 0
    case short = 30
    case minute = 60

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .all: return "全部时长"
        case .short: return "30 秒内"
        case .minute: return "60 秒内"
        }
    }
}

/// 短视频：上下整页翻动，智能目录均衡随机推荐（未看优先 + 同目录打散轮询），支持一键刷新队列、预加载下一条、双击暂停、长按 2x、横滑 seek。
struct ShortVideosView: View {
    @EnvironmentObject private var model: AppModel

    @State private var items: [LibraryAsset] = []
    @State private var candidatePool: [LibraryAsset] = []
    @State private var nextCursor: String?
    @State private var currentID: String?
    @State private var loading = false
    @State private var loadingMore = false
    @State private var errorText = ""
    @State private var refreshTurns = 0
    @State private var toastText: String?
    @State private var toastTask: Task<Void, Never>?

    @State private var player = AVPlayer()
    @AppStorage("pml.shortVideo.muted") private var muted = true
    @State private var isPlaying = false
    @State private var progress: Double = 0
    @State private var duration: Double = 0
    @State private var isBuffering = false
    @State private var favorites: Set<String> = []
    @State private var seenIDs: Set<String> = []
    @State private var currentAsset: LibraryAsset?

    @State private var scope: ShortsScope = .all
    @State private var durationFilter: ShortsDuration = .all
    @State private var authorFilterId: String?
    @State private var authorFilterName: String?
    @State private var isBinge = false
    @State private var bingeName = ""
    @State private var savedRandomQueue: [LibraryAsset] = []
    @State private var savedRandomID: String?

    @State private var preloadedID: String?
    @State private var preloadedItem: AVPlayerItem?
    @State private var activateGeneration = 0
    @State private var failedDirectID: String?
    @State private var directStatusObserver: NSKeyValueObservation?
    @State private var lastSavedID: String?
    @State private var lastSavedAt: Double = 0
    @State private var restoringProgressID: String?

    @State private var authorSheet: LibraryAuthor?
    @State private var systemPlayer: ShortVideoPlayerItem?
    @State private var directoryTarget: HomeDirectoryTarget?
    @State private var hudIcon: String?
    @State private var hudTask: Task<Void, Never>?
    @State private var timeObserver: Any?
    @State private var endObserver: NSObjectProtocol?

    @State private var isSeeking = false
    @State private var seekResume = false
    @State private var isLongPressing = false
    @State private var hasFrame = false
    @State private var scrubTarget: Double?

    @ObservedObject private var covers = ThumbnailService.shared

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(items) { item in
                        slide(item: item)
                            .containerRelativeFrame([.horizontal, .vertical])
                    }
                    if loadingMore {
                        ProgressView().tint(.white).padding(24)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $currentID)
            .scrollIndicators(.hidden)
            .background(Color.black)
        }
        .overlay(alignment: .top) { topBar }
        .overlay(alignment: .trailing) { rightRail.padding(.bottom, 104) }
        .overlay(alignment: .bottom) { bottomInfo }
        .overlay(alignment: .center) { centerOverlay }
        .overlay { scrubOverlay }
        .toolbar(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .tabBar)
        .task {
            configureAudioSession()
            addTimeObserver()
            addEndObserver()
            if items.isEmpty {
                await loadFeed(reset: true)
            } else if let currentID {
                await activate(currentID)
            }
        }
        .onChange(of: currentID) { _, newValue in
            Task {
                await activate(newValue)
                await loadMoreIfNeeded(current: newValue)
            }
        }
        .onChange(of: scope) { _, _ in Task { await resetAndReload() } }
        .onChange(of: durationFilter) { _, _ in Task { await resetAndReload() } }
        .onDisappear {
            directStatusObserver?.invalidate()
            directStatusObserver = nil
            saveProgress(force: true)
            if let timeObserver { player.removeTimeObserver(timeObserver) }
            timeObserver = nil
            if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
            endObserver = nil
            player.pause()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        .sheet(item: $authorSheet) { author in
            NavigationStack {
                AuthorProfileView(author: author)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") { authorSheet = nil }
                        }
                    }
            }
            .environmentObject(model)
        }
        .sheet(item: $systemPlayer) { item in
            SystemPlayerView(url: item.url).ignoresSafeArea()
        }
        .sheet(item: $directoryTarget) { target in
            NavigationStack {
                DirectoryView(root: target.root, path: target.path)
                    .environmentObject(model)
            }
        }
        .overlay {
            if items.isEmpty && !loading && !errorText.isEmpty {
                ContentUnavailableView("短视频不可用", systemImage: "play.slash", description: Text(errorText))
            } else if items.isEmpty && !loading {
                VStack(spacing: 14) {
                    ContentUnavailableView("还没有短视频", systemImage: "play.rectangle", description: Text("扫描资料库后，mp4 / mov / m4v / webm 会进入短视频。"))
                    Button {
                        Task { await refreshQueue() }
                    } label: {
                        Label("刷新队列", systemImage: "arrow.triangle.2.circlepath")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .background(Color.black)
        .preferredColorScheme(.dark)
    }

    private func slide(item: LibraryAsset) -> some View {
        ShortVideoSlide(
            item: item,
            player: player,
            isCurrent: item.id == currentID,
            isPlaying: isPlaying && item.id == currentID,
            poster: covers.images[item.thumbnailAssetId ?? item.id],
            showPoster: item.id != currentID || !hasFrame,
            isBuffering: isBuffering && item.id == currentID,
            scrubDuration: duration,
            scrubTime: progress,
            onScrubBegin: { beginScrub() },
            onScrubPreview: { scrubTarget = $0 },
            onScrubEnd: { finishScrub($0) },
            onSingleTap: { togglePlayback() },
            onDoubleTap: { pauseOrResume() },
            onLongPress: { pressing in
                guard item.id == currentID else { return }
                if pressing {
                    isLongPressing = true
                    player.rate = 2
                    showHUD("2x")
                } else if isLongPressing {
                    isLongPressing = false
                    player.rate = 1
                    hudIcon = nil
                }
            }
        )
        .id(item.id)
        .clipped()
    }

    // MARK: - 顶部 / 右侧 / 底部

    private var topBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Menu {
                    Picker("范围", selection: $scope) {
                        ForEach(ShortsScope.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    Divider()
                    Picker("时长", selection: $durationFilter) {
                        ForEach(ShortsDuration.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    if authorFilterId != nil || isBinge {
                        Divider()
                        Button("退出筛选", systemImage: "xmark") { clearContextFilter() }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                        Text(contextLabel)
                            .lineLimit(1)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.35), in: Capsule())
                }

                if isBinge {
                    Button {
                        exitBingeMode()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "xmark.circle.fill")
                            Text("退出连播")
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color.accentColor.opacity(0.85), in: Capsule())
                    }
                }

                Spacer()

                Button {
                    Task { await refreshQueue() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 13, weight: .semibold))
                            .rotationEffect(.degrees(Double(refreshTurns) * 360))
                            .animation(.easeInOut(duration: 0.55), value: refreshTurns)
                        Text("刷新队列")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.35), in: Capsule())
                }
                .disabled(loading)
                .accessibilityLabel("刷新随机播放队列")

                Button(action: toggleMute) {
                    Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.black.opacity(0.35), in: Circle())
                }

                Menu {
                    Button { Task { await refreshQueue() } } label: {
                        Label("刷新随机队列", systemImage: "arrow.triangle.2.circlepath")
                    }
                    Divider()
                    Button { Task { await openAuthor() } } label: {
                        Label("作者主页", systemImage: "person.crop.circle")
                    }
                    .disabled(currentAsset?.authorId == nil)
                    if let id = currentAsset?.authorId, let name = currentAsset?.authorName {
                        Button {
                            authorFilterId = id
                            authorFilterName = name
                            Task { await resetAndReload() }
                        } label: {
                            Label("只看作者：\(name)", systemImage: "person.crop.circle.badge.checkmark")
                        }
                    }
                    Button { Task { await openDirectory() } } label: {
                        Label("所在目录", systemImage: "folder")
                    }
                    .disabled(currentAsset?.rootId == nil)
                    Button { Task { await startBinge() } } label: {
                        Label("连播当前目录", systemImage: "rectangle.stack.badge.play")
                    }
                    .disabled(currentAsset == nil)
                    Button { Task { await openSystemPlayer() } } label: {
                        Label("系统播放器", systemImage: "rectangle.inset.filled.and.person.filled")
                    }
                    .disabled(currentAsset == nil)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.black.opacity(0.35), in: Circle())
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)

            if let toastText {
                Text(toastText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private var rightRail: some View {
        VStack(spacing: 18) {
            Button {
                let generator = UIImpactFeedbackGenerator(style: .light)
                generator.impactOccurred()
                Task { await openAuthor() }
            } label: {
                ZStack {
                    Circle().fill(.ultraThinMaterial)
                    if let authorId = currentAsset?.authorId {
                        AssetThumbnailView(assetId: authorId, contentMode: .fill) {
                            Text(String((currentAsset?.authorName ?? "?").prefix(1)))
                                .font(.headline.weight(.bold))
                                .foregroundStyle(.white)
                        }
                    } else {
                        Text(String((currentAsset?.authorName ?? "?").prefix(1)))
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 48, height: 48)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 1.5))
                .shadow(color: .black.opacity(0.35), radius: 4, x: 0, y: 2)
            }

            Button(action: likeCurrent) {
                VStack(spacing: 3) {
                    Image(systemName: isLiked ? "heart.fill" : "heart")
                        .font(.system(size: 28))
                        .foregroundStyle(isLiked ? Color.pink : Color.white)
                    Text("收藏")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.9))
                }
            }

            Button { Task { await toggleBinge() } } label: {
                VStack(spacing: 3) {
                    Image(systemName: isBinge ? "rectangle.stack.fill" : "rectangle.stack")
                        .font(.system(size: 24))
                        .foregroundStyle(isBinge ? Color.accentColor : Color.white)
                    Text(isBinge ? "退出连播" : "连播")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.9))
                }
            }

            Button { Task { await refreshQueue() } } label: {
                VStack(spacing: 3) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 23, weight: .semibold))
                        .foregroundStyle(.white)
                        .rotationEffect(.degrees(Double(refreshTurns) * 360))
                        .animation(.easeInOut(duration: 0.55), value: refreshTurns)
                    Text("刷新")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.9))
                }
            }
            .disabled(loading)
        }
        .padding(.trailing, 14)
    }

    private var bottomInfo: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 3) {
                    if let author = currentAsset?.authorName, !author.isEmpty {
                        Button {
                            let generator = UIImpactFeedbackGenerator(style: .light)
                            generator.impactOccurred()
                            Task { await openAuthor() }
                        } label: {
                            HStack(spacing: 4) {
                                Text("@\(author)")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.7))
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    Text(currentAsset?.fileName ?? "")
                        .font(.footnote)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Text("\(pmlFormatTime(Int64(progress))) / \(pmlFormatTime(Int64(duration)))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.8))
            }
            progressBar
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .padding(.top, 18)
        .background(
            LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
        )
    }

    private var progressBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25))
                Capsule().fill(.white)
                    .frame(width: geo.size.width * CGFloat(duration > 0 ? min(max(progress / duration, 0), 1) : 0))
            }
            .frame(height: 3)
            .frame(maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard duration > 0 else { return }
                        if !isSeeking {
                            isSeeking = true
                            seekResume = isPlaying
                            player.pause()
                        }
                        let ratio = min(max(value.location.x / max(1, geo.size.width), 0), 1)
                        progress = ratio * duration
                        player.seek(to: CMTime(seconds: progress, preferredTimescale: 600), toleranceBefore: .init(seconds: 0.4, preferredTimescale: 600), toleranceAfter: .init(seconds: 0.4, preferredTimescale: 600))
                    }
                    .onEnded { _ in
                        isSeeking = false
                        if seekResume { player.play(); isPlaying = true }
                        saveProgress(force: true)
                    }
            )
        }
        .frame(height: 16)
    }

    private var scrubOverlay: some View {
        Group {
            if let scrubTarget {
                VStack(spacing: 6) {
                    Text(pmlFormatTime(Int64(scrubTarget)))
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("/ \(pmlFormatTime(Int64(duration)))")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.75))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
                .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .allowsHitTesting(false)
            }
        }
    }

    private func beginScrub() {
        guard !isSeeking else { return }
        isSeeking = true
        seekResume = isPlaying
        player.pause()
    }

    private func finishScrub(_ target: Double?) {
        defer {
            isSeeking = false
            scrubTarget = nil
        }
        guard let target else {
            if seekResume { player.play(); isPlaying = true }
            return
        }
        progress = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .init(seconds: 0.35, preferredTimescale: 600), toleranceAfter: .init(seconds: 0.35, preferredTimescale: 600))
        if seekResume {
            player.play()
            isPlaying = true
        }
        saveProgress(force: true)
    }

    private var centerOverlay: some View {
        ZStack {
            if isBuffering || (loading && items.isEmpty) {
                ProgressView().controlSize(.large).tint(.white)
            } else if let hudIcon {
                Image(systemName: hudIcon)
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(20)
                    .background(.ultraThinMaterial, in: Circle())
            } else if !isPlaying, currentID != nil {
                Button(action: togglePlayback) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(24)
                        .background(.black.opacity(0.35), in: Circle())
                }
            }
        }
        .allowsHitTesting(!isBuffering)
    }

    // MARK: - 智能随机推荐算法（对齐 Web 端 orderedShortFeed）

    private var contextLabel: String {
        if isBinge { return "连播 · \(bingeName)" }
        if let authorFilterName { return "作者 · \(authorFilterName)" }
        return scope.title
    }

    /// 对齐 Web 端 `orderedShortFeed(values, avoidId)`：
    /// 1. 按 `parentPath`（所属目录/合集）分桶，每个桶再按 `seenIDs` 拆分为 `fresh`（未看）和 `watched`（已看）；
    /// 2. 先轮询抽取所有桶的 `fresh` 视频，再轮询抽取 `watched` 视频；每轮将活跃目录桶随机洗牌后各随机抽 1 条；
    /// 3. 彻底解决简单洗牌导致大合集连续出现、体感重复的问题，并保证刷新后首条不与刚看的 `avoidId` 重复。
    private func orderedShortFeed(_ values: [LibraryAsset], avoidId: String? = nil) -> [LibraryAsset] {
        var seen = Set<String>()
        var uniqueValues: [LibraryAsset] = []
        uniqueValues.reserveCapacity(values.count)
        for item in values where seen.insert(item.id).inserted {
            uniqueValues.append(item)
        }
        guard uniqueValues.count > 1 else { return uniqueValues }

        struct Bucket {
            var fresh: [LibraryAsset] = []
            var watched: [LibraryAsset] = []
        }

        var groups: [String: Bucket] = [:]
        for item in uniqueValues {
            let key = "path:\(item.parentPath.isEmpty ? "/" : item.parentPath)"
            var bucket = groups[key] ?? Bucket()
            if seenIDs.contains(item.id) {
                bucket.watched.append(item)
            } else {
                bucket.fresh.append(item)
            }
            groups[key] = bucket
        }

        var result: [LibraryAsset] = []
        result.reserveCapacity(uniqueValues.count)

        func takeRound(isFresh: Bool) {
            var activeKeys = groups.keys.filter { key in
                guard let bucket = groups[key] else { return false }
                return isFresh ? !bucket.fresh.isEmpty : !bucket.watched.isEmpty
            }
            while !activeKeys.isEmpty {
                activeKeys.shuffle()
                for key in activeKeys {
                    guard var bucket = groups[key] else { continue }
                    if isFresh {
                        guard !bucket.fresh.isEmpty else { continue }
                        let idx = Int.random(in: 0..<bucket.fresh.count)
                        result.append(bucket.fresh.remove(at: idx))
                    } else {
                        guard !bucket.watched.isEmpty else { continue }
                        let idx = Int.random(in: 0..<bucket.watched.count)
                        result.append(bucket.watched.remove(at: idx))
                    }
                    groups[key] = bucket
                }
                activeKeys.removeAll { key in
                    guard let bucket = groups[key] else { return true }
                    return isFresh ? bucket.fresh.isEmpty : bucket.watched.isEmpty
                }
            }
        }

        takeRound(isFresh: true)
        takeRound(isFresh: false)

        if let avoidId, result.count > 1, result[0].id == avoidId {
            if let replacement = result.firstIndex(where: { $0.id != avoidId }) {
                result.swapAt(0, replacement)
            }
        }
        return result
    }

    /// 生成基于资产哈希环（`asset_<16hex>`）的随机游标起点，确保每次进入或刷新队列都能从全库不同区间随机采样。
    private func randomCatalogCursor() -> String {
        let prefix = Int.random(in: 0..<0xd800)
        return String(format: "v2catalog|asset_%04x", prefix)
    }

    @MainActor
    private func hydrateState(client: PMLAPIClient) async throws {
        async let favoriteIDs = client.favoriteIds()
        async let historyIDs = client.playbackHistoryIds()
        let (canonicalFavorites, canonicalHistory) = try await (favoriteIDs, historyIDs)
        favorites = Set(canonicalFavorites)
        seenIDs = Set(canonicalHistory)
    }

    private func matchesScope(_ asset: LibraryAsset) -> Bool {
        if let maxDur = durationFilter.rawValue > 0 ? Int64(durationFilter.rawValue) : nil,
           let dur = asset.durationSeconds, dur > maxDur {
            return false
        }
        if let authorFilterId, !authorFilterId.isEmpty, asset.authorId != authorFilterId {
            return false
        }
        switch scope {
        case .all: return true
        case .unwatched: return !seenIDs.contains(asset.id)
        case .favorites: return favorites.contains(asset.id)
        }
    }

    /// 一键刷新随机队列：保留历史状态、重新在全库随机采样并按目录均衡洗牌，立即切到新队列首条播放。
    @MainActor
    private func refreshQueue() async {
        guard !loading else { return }
        refreshTurns += 1
        let previousID = currentAsset?.id ?? currentID
        if isBinge {
            isBinge = false
            bingeName = ""
            savedRandomQueue = []
        }
        await loadFeed(reset: true, avoidId: previousID, isManualRefresh: true)
        showToast("已刷新随机队列")
    }

    private func showToast(_ text: String) {
        withAnimation(.easeInOut(duration: 0.2)) {
            toastText = text
        }
        toastTask?.cancel()
        toastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled {
                withAnimation(.easeInOut(duration: 0.2)) {
                    toastText = nil
                }
            }
        }
    }

    private func loadFeed(reset: Bool, avoidId: String? = nil, isManualRefresh: Bool = false) async {
        guard let client = model.apiClient else { return }
        if reset {
            guard !loading else { return }
            loading = true
            errorText = ""
        } else {
            guard !loadingMore, nextCursor != nil else { return }
            loadingMore = true
        }
        do {
            if reset {
                try? await hydrateState(client: client)
            }

            if scope == .favorites && reset {
                let favAssets = (try? await client.favoriteAssets(limit: 240)) ?? []
                let videos = favAssets.filter { $0.mediaType == "video" && matchesScope($0) }
                let ordered = orderedShortFeed(videos, avoidId: avoidId)
                items = ordered
                nextCursor = nil
                loading = false
                loadingMore = false
                if let firstID = ordered.first?.id {
                    currentID = firstID
                    await activate(firstID, force: true)
                }
                return
            }

            var rawBatch: [LibraryAsset] = []
            let useRandomStart = reset && (authorFilterId == nil || authorFilterId?.isEmpty == true)
            var cursor: String? = reset ? (useRandomStart ? randomCatalogCursor() : nil) : nextCursor
            var wrappedAround = false
            var attempts = 0
            let maxAttempts = reset ? 3 : 2

            while attempts < maxAttempts {
                let page = try await client.shortVideoFeed(
                    cursor: cursor,
                    limit: 48,
                    authorId: authorFilterId,
                    maxDurationSeconds: durationFilter.rawValue
                )
                let filtered = page.items.filter { matchesScope($0) }
                rawBatch.append(contentsOf: filtered)
                nextCursor = page.nextCursor
                cursor = page.nextCursor
                attempts += 1

                // 如果从随机哈希游标起步到达末尾，自动回绕到开头补齐候选池
                if cursor == nil && useRandomStart && !wrappedAround && rawBatch.count < 36 {
                    wrappedAround = true
                    cursor = nil
                    nextCursor = nil
                    continue
                }
                if cursor == nil || rawBatch.count >= (reset ? 48 : 24) {
                    break
                }
            }

            // 维护会话候选池，让手动刷新队列时拥有更丰富的跨目录候选样本
            var poolById: [String: LibraryAsset] = [:]
            for item in candidatePool where matchesScope(item) {
                poolById[item.id] = item
            }
            for item in rawBatch {
                poolById[item.id] = item
            }
            if poolById.count > 360 {
                candidatePool = Array(poolById.values.shuffled().prefix(360))
            } else {
                candidatePool = Array(poolById.values)
            }

            if reset {
                let sourcePool = isManualRefresh && candidatePool.count > rawBatch.count ? candidatePool : rawBatch
                let ordered = orderedShortFeed(sourcePool, avoidId: avoidId)
                items = ordered
                loading = false
                loadingMore = false
                if let firstID = ordered.first?.id {
                    currentID = firstID
                    await activate(firstID, force: true)
                }
            } else {
                let existingIDs = Set(items.map(\.id))
                let freshItems = rawBatch.filter { !existingIDs.contains($0.id) }
                let shuffledMore = orderedShortFeed(freshItems, avoidId: currentID)
                items.append(contentsOf: shuffledMore)
                loadingMore = false
                loading = false
            }
        } catch {
            if !pmlIsCancellation(error) {
                errorText = error.localizedDescription
            }
            loading = false
            loadingMore = false
        }
    }

    @MainActor
    private func loadMoreIfNeeded(current id: String?) async {
        guard !isBinge else { return }
        guard let id, let index = items.firstIndex(where: { $0.id == id }) else { return }
        guard nextCursor != nil, index >= items.count - 3, !loading, !loadingMore else { return }
        await loadFeed(reset: false)
    }

    @MainActor
    private func activate(_ id: String?, force: Bool = false) async {
        guard let id,
              let asset = items.first(where: { $0.id == id }) else { return }
        if !force && id == currentAsset?.id { return }

        saveProgress(force: true)
        activateGeneration += 1
        let generation = activateGeneration
        hasFrame = false
        scrubTarget = nil
        currentAsset = asset
        restoringProgressID = id
        lastSavedID = nil
        lastSavedAt = 0
        player.pause()
        isPlaying = false
        progress = 0
        duration = 0

        if let preloadedID, preloadedID == id, let preloadedItem {
            player.replaceCurrentItem(with: preloadedItem)
            self.preloadedID = nil
            self.preloadedItem = nil
        } else {
            guard let source = await model.playbackSource(assetId: asset.id, remotePath: asset.remotePath) else { return }
            guard generation == activateGeneration, currentID == id else { return }
            player.replaceCurrentItem(with: makeItem(source.url))
        }

        guard generation == activateGeneration else { return }
        observeDirectExpiry(asset: asset, generation: generation)
        player.isMuted = muted
        player.play()
        isPlaying = true
        coversPrefetch()
        Task { await restoreProgressAndMarkSeen(assetId: id, generation: generation) }
        Task { await preloadNext(after: id) }
    }

    @MainActor
    private func observeDirectExpiry(asset: LibraryAsset, generation: Int) {
        directStatusObserver?.invalidate()
        failedDirectID = nil
        guard let item = player.currentItem else { return }
        directStatusObserver = item.observe(\.status, options: [.initial, .new]) { observed, _ in
            DispatchQueue.main.async {
                guard generation == activateGeneration, currentAsset?.id == asset.id,
                      observed === player.currentItem, observed.status == .failed,
                      failedDirectID != asset.id else { return }
                failedDirectID = asset.id
                player.pause()
                isPlaying = false
                isBuffering = false
                model.playbackError = DirectPlaybackPolicy.failureMessage
            }
        }
    }

    private func preloadNext(after id: String) async {
        guard let index = items.firstIndex(where: { $0.id == id }),
              items.indices.contains(index + 1) else { return }
        let next = items[index + 1]
        guard preloadedID != next.id,
              let source = await model.playbackSource(assetId: next.id, remotePath: next.remotePath) else { return }
        guard currentID == id else { return }
        let item = makeItem(source.url)
        item.preferredForwardBufferDuration = 2
        preloadedID = next.id
        preloadedItem = item
    }

    private func coversPrefetch() {
        guard let client = model.apiClient else { return }
        let ids = items.prefix(8).compactMap { $0.thumbnailAssetId ?? $0.id }
        covers.prefetch(assetIds: Array(ids), client: client)
    }

    private func makeItem(_ url: URL) -> AVPlayerItem {
        // Source already passed DirectPlaybackPolicy; never forward API credentials.
        AVPlayerItem(url: url)
    }

    @MainActor
    private func restoreProgressAndMarkSeen(assetId: String, generation: Int) async {
        var loadedProgress = false
        defer {
            if loadedProgress, activateGeneration == generation, restoringProgressID == assetId {
                restoringProgressID = nil
            }
        }
        guard let client = model.apiClient else { return }
        do {
            let saved = try await client.playbackProgress(assetId: assetId)
            loadedProgress = true
            guard activateGeneration == generation, currentID == assetId else { return }
            if saved > 2 {
                try await Task.sleep(nanoseconds: 350_000_000)
                guard activateGeneration == generation, currentID == assetId else { return }
                let total = player.currentItem?.duration.seconds ?? 0
                if !(total.isFinite && total > 5 && saved >= total - 2) {
                    _ = await player.seek(
                        to: CMTime(seconds: saved, preferredTimescale: 600),
                        toleranceBefore: .init(seconds: 0.5, preferredTimescale: 600),
                        toleranceAfter: .init(seconds: 0.5, preferredTimescale: 600)
                    )
                    guard activateGeneration == generation, currentID == assetId else { return }
                    progress = saved
                }
            }
            let current = player.currentTime().seconds
            let position = max(saved, current.isFinite ? max(0, current) : 0)
            try await client.setPlaybackProgress(assetId: assetId, seconds: position)
            seenIDs.insert(assetId)
        } catch {
            if !pmlIsCancellation(error) { errorText = error.localizedDescription }
        }
    }

    private func saveProgress(force: Bool = false) {
        guard let asset = currentAsset, !isSeeking,
              restoringProgressID != asset.id else { return }
        let seconds = player.currentTime().seconds
        guard seconds.isFinite, seconds > 0 else { return }
        if !force, lastSavedID == asset.id, abs(seconds - lastSavedAt) < 2 { return }
        lastSavedAt = seconds
        lastSavedID = asset.id
        guard let client = model.apiClient else { return }
        Task {
            do {
                try await client.setPlaybackProgress(assetId: asset.id, seconds: seconds)
                seenIDs.insert(asset.id)
            } catch {
                if !pmlIsCancellation(error) { errorText = error.localizedDescription }
            }
        }
    }

    @MainActor
    private func resetAndReload() async {
        let previousID = currentAsset?.id ?? currentID
        saveProgress(force: true)
        activateGeneration += 1
        restoringProgressID = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        preloadedID = nil
        preloadedItem = nil
        items = []
        currentID = nil
        currentAsset = nil
        isPlaying = false
        isBinge = false
        bingeName = ""
        savedRandomQueue = []
        await loadFeed(reset: true, avoidId: previousID)
    }

    private func togglePlayback() {
        if player.timeControlStatus == .playing {
            player.pause()
            isPlaying = false
            showHUD("pause.fill")
        } else {
            player.play()
            isPlaying = true
            showHUD("play.fill")
        }
    }

    private func pauseOrResume() {
        if player.timeControlStatus == .playing {
            player.pause()
            isPlaying = false
            showHUD("pause.fill")
        } else {
            player.play()
            isPlaying = true
            showHUD("play.fill")
        }
    }

    private func toggleMute() {
        muted.toggle()
        player.isMuted = muted
        showHUD(muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
    }

    private var isLiked: Bool {
        guard let id = currentAsset?.id else { return false }
        return favorites.contains(id)
    }

    private func likeCurrent() {
        guard let asset = currentAsset, let client = model.apiClient else { return }
        Task {
            if let liked = try? await client.toggleFavorite(assetId: asset.id) {
                if liked { favorites.insert(asset.id) } else { favorites.remove(asset.id) }
            }
        }
        showHUD("heart.fill")
    }

    @MainActor
    private func openAuthor() async {
        guard let asset = currentAsset, let client = model.apiClient else { return }
        let authorId = asset.authorId
        let authorName = asset.authorName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if authorId == nil && (authorName == nil || authorName!.isEmpty) {
            showToast("该视频未关联创作者")
            return
        }
        if let authorId, !authorId.isEmpty {
            if let authors = try? await client.libraryAuthors(filter: "all", authorId: authorId),
               let matched = authors.first(where: { $0.id == authorId }) ?? authors.first {
                authorSheet = matched
                return
            }
        }
        if let authors = try? await client.libraryAuthors(filter: "all") {
            let matched = authors.first(where: { a in
                if let authorId, a.id == authorId { return true }
                if let authorName, !authorName.isEmpty {
                    if a.name.localizedCaseInsensitiveCompare(authorName) == .orderedSame { return true }
                    if a.aliases.contains(where: { $0.localizedCaseInsensitiveCompare(authorName) == .orderedSame }) { return true }
                }
                return false
            })
            if let matched {
                authorSheet = matched
                return
            }
        }
        showToast("未找到对应创作者主页")
    }

    @MainActor
    private func toggleBinge() async {
        if isBinge {
            exitBingeMode()
        } else {
            await startBinge()
        }
    }

    @MainActor
    private func startBinge() async {
        guard let client = model.apiClient, let asset = currentAsset,
              let all = try? await client.libraryAssets(filter: "videos", limit: 500) else { return }
        let directory = all
            .filter { $0.parentPath == asset.parentPath }
            .sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
        guard !directory.isEmpty else { return }
        if !isBinge {
            savedRandomQueue = items
            savedRandomID = currentID
        }
        items = directory
        isBinge = true
        bingeName = String((asset.parentPath as NSString).lastPathComponent)
        authorFilterId = nil
        authorFilterName = nil
        currentID = asset.id
        await activate(asset.id, force: true)
        showToast("已进入目录连播（\(directory.count) 条）")
    }

    @MainActor
    private func exitBingeMode() {
        guard isBinge else { return }
        isBinge = false
        bingeName = ""
        if !savedRandomQueue.isEmpty {
            items = savedRandomQueue
            let targetID = savedRandomID ?? savedRandomQueue.first?.id
            savedRandomQueue = []
            savedRandomID = nil
            currentID = targetID
            Task { await activate(targetID, force: true) }
            showToast("已返回随机队列")
        } else {
            Task { await resetAndReload() }
        }
    }

    private func clearContextFilter() {
        isBinge = false
        bingeName = ""
        savedRandomQueue = []
        authorFilterId = nil
        authorFilterName = nil
        Task { await resetAndReload() }
    }

    @MainActor
    private func openSystemPlayer() async {
        guard let asset = currentAsset,
              let source = await model.playbackSource(assetId: asset.id, remotePath: asset.remotePath) else { return }
        systemPlayer = ShortVideoPlayerItem(url: source.url, title: asset.fileName)
    }

    @MainActor
    private func openDirectory() async {
        guard let client = model.apiClient, let asset = currentAsset, let rootId = asset.rootId,
              let roots = try? await client.moduleDirectories(),
              let root = roots.first(where: { $0.id == rootId }) else { return }
        directoryTarget = HomeDirectoryTarget(
            root: root,
            path: asset.parentPath.isEmpty ? root.remotePath : asset.parentPath
        )
    }

    private func showHUD(_ icon: String) {
        hudIcon = icon
        hudTask?.cancel()
        hudTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            if !Task.isCancelled { hudIcon = nil }
        }
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [])
        try? session.setActive(true)
    }

    private func addEndObserver() {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [self] note in
            guard let ended = note.object as? AVPlayerItem,
                  ended == player.currentItem else { return }
            Task { @MainActor in
                if let currentID,
                   let idx = items.firstIndex(where: { $0.id == currentID }),
                   items.indices.contains(idx + 1) {
                    let nextID = items[idx + 1].id
                    withAnimation(.easeInOut(duration: 0.25)) {
                        self.currentID = nextID
                    }
                } else {
                    await player.seek(to: .zero)
                    player.play()
                }
            }
        }
    }

    private func addTimeObserver() {
        guard timeObserver == nil else { return }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { time in
            let seconds = time.seconds
            if seconds.isFinite, !isSeeking { progress = seconds }
            if seconds > 0.12 { hasFrame = true }
            if let total = player.currentItem?.duration.seconds, total.isFinite { duration = total }
            isBuffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            if Int(seconds) % 2 == 0 { saveProgress() }
        }
    }
}

private struct ShortVideoPlayerItem: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
}

private struct SystemPlayerView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        let player = AVPlayer(url: url)
        controller.player = player
        player.play()
        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {}
}

private struct ShortVideoSlide: View {
    let item: LibraryAsset
    let player: AVPlayer
    let isCurrent: Bool
    let isPlaying: Bool
    let poster: UIImage?
    var showPoster = true
    let isBuffering: Bool
    var scrubDuration: Double = 0
    var scrubTime: Double = 0
    var onScrubBegin: () -> Void = {}
    var onScrubPreview: (Double) -> Void = { _ in }
    var onScrubEnd: (Double?) -> Void = { _ in }
    let onSingleTap: () -> Void
    let onDoubleTap: () -> Void
    let onLongPress: (Bool) -> Void

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                if isCurrent {
                    PlayerLayerContainer(player: player, gravity: .resizeAspectFill)
                        .frame(width: geo.size.width, height: geo.size.height)
                }
                if let poster, showPoster || !isCurrent {
                    Image(uiImage: poster)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .opacity(isCurrent && !showPoster ? 0 : 1)
                        .animation(.easeOut(duration: 0.35), value: showPoster)
                        .allowsHitTesting(false)
                }
                if isCurrent {
                    HorizontalScrubPad(
                        enabled: scrubDuration > 1,
                        duration: scrubDuration,
                        currentTime: scrubTime,
                        onBegin: onScrubBegin,
                        onPreview: onScrubPreview,
                        onEnd: onScrubEnd
                    )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture { onSingleTap() }
            .simultaneousGesture(
                SpatialTapGesture(count: 2).onEnded { _ in onDoubleTap() }
            )
            .onLongPressGesture(minimumDuration: 0.35, pressing: { pressing in
                onLongPress(pressing)
            }, perform: {})
        }
    }
}

/// 只在明确横滑时接管。竖滑让手势失败，列表分页仍能滚动。
private struct HorizontalScrubPad: UIViewRepresentable {
    var enabled: Bool
    var duration: Double
    var currentTime: Double
    var onBegin: () -> Void
    var onPreview: (Double) -> Void
    var onEnd: (Double?) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pan(_:)))
        pan.delegate = context.coordinator
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.enabled = enabled
        context.coordinator.duration = duration
        context.coordinator.currentTime = currentTime
        context.coordinator.onBegin = onBegin
        context.coordinator.onPreview = onPreview
        context.coordinator.onEnd = onEnd
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var enabled = false
        var duration = 0.0
        var currentTime = 0.0
        var onBegin: () -> Void = {}
        var onPreview: (Double) -> Void = { _ in }
        var onEnd: (Double?) -> Void = { _ in }
        private var origin = 0.0

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard enabled, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y) * 1.35 && abs(velocity.x) > 80
        }

        @objc func pan(_ pan: UIPanGestureRecognizer) {
            guard let view = pan.view else { return }
            let width = max(view.bounds.width, 1)
            let span = max(duration, 0.1)
            let target = min(max(0, origin + Double(pan.translation(in: view).x / width) * span), span)
            switch pan.state {
            case .began:
                origin = currentTime
                onBegin()
                onPreview(min(max(0, origin), span))
            case .changed:
                onPreview(target)
            case .ended:
                onEnd(target)
            default:
                onEnd(nil)
            }
        }
    }
}
