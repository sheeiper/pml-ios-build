import Foundation
import SwiftUI

/// 定位作者对应的真实目录：优先路径中与作者名匹配的层级，否则取作品公共父目录。
func pmlResolveAuthorFolder(assets: [LibraryAsset], roots: [LibraryRoot], authorName: String) -> (root: LibraryRoot, path: String)? {
    guard !assets.isEmpty else { return nil }
    let cleanName = authorName
        .replacingOccurrences(of: #"[\[\]【】()（）]"#, with: "", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
    func clean(_ value: String) -> String {
        value.replacingOccurrences(of: #"[\[\]【】()（）]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }
    func rootFor(_ asset: LibraryAsset) -> LibraryRoot? {
        if let rootId = asset.rootId, let exact = roots.first(where: { $0.id == rootId }) {
            return exact
        }
        return roots.first { asset.parentPath.hasPrefix($0.remotePath) }
    }

    if !cleanName.isEmpty {
        for asset in assets {
            guard let root = rootFor(asset) else { continue }
            let segments = asset.parentPath.split(separator: "/").map(String.init)
            for (index, segment) in segments.enumerated() {
                let value = clean(segment)
                guard !value.isEmpty else { continue }
                if value.contains(cleanName) || cleanName.contains(value) {
                    return (root, "/" + segments.prefix(index + 1).joined(separator: "/"))
                }
            }
        }
    }

    guard let firstRoot = rootFor(assets[0]) else { return nil }
    let parents = assets.map(\.parentPath).filter { !$0.isEmpty }
    if !parents.isEmpty {
        let split = parents.map { $0.split(separator: "/").map(String.init) }
        var common = split[0]
        for parts in split.dropFirst() {
            var prefix: [String] = []
            for (lhs, rhs) in zip(common, parts) where lhs == rhs {
                prefix.append(lhs)
            }
            common = prefix
        }
        if !common.isEmpty {
            return (firstRoot, "/" + common.joined(separator: "/"))
        }
        if let shallowest = parents.min(by: { $0.split(separator: "/").count < $1.split(separator: "/").count }) {
            return (firstRoot, shallowest)
        }
    }
    return (firstRoot, firstRoot.remotePath)
}
/// 分类/文件夹显示名：只保留最后一级，并去掉 “1-”/“1_”/“1.” 这类排序前缀。
func pmlDisplayName(_ raw: String) -> String {
    let last = raw.split(separator: "/").last.map(String.init) ?? raw
    let cleaned = last.replacingOccurrences(
        of: #"^\s*\d+\s*[-_.、]\s*"#,
        with: "",
        options: .regularExpression
    )
    return cleaned.isEmpty ? last : cleaned
}

struct AuthorFolderItem: Identifiable {
    let id: String
    let name: String
    let count: Int
}

struct AuthorFolderSnapshot {
    let root: LibraryRoot
    let basePath: String
    let folders: [AuthorFolderItem]
    let files: [LibraryAsset]
}

/// 选择作者作品最多的根目录，并取这些作品的公共父目录，直接展示该层内容。
func pmlAuthorSnapshot(assets: [LibraryAsset], roots: [LibraryRoot]) -> AuthorFolderSnapshot? {
    let grouped = Dictionary(grouping: assets, by: { $0.rootId })
    guard let primary = grouped.max(by: { $0.value.count < $1.value.count }),
          let root = roots.first(where: { $0.id == primary.key }) else { return nil }

    let basePrefix = root.remotePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    func components(_ asset: LibraryAsset) -> [String]? {
        let full = asset.remotePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard full.hasPrefix(basePrefix) else { return nil }
        let rel = String(full.dropFirst(basePrefix.count))
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return rel.split(separator: "/").map(String.init)
    }

    var common: [String]? = nil
    for asset in primary.value {
        guard let parts = components(asset), parts.count > 1 else { continue }
        let dirs = Array(parts.dropLast())
        if common == nil {
            common = dirs
        } else if var current = common {
            var prefix: [String] = []
            for (lhs, rhs) in zip(current, dirs) where lhs == rhs {
                prefix.append(lhs)
            }
            current = prefix
            common = current
        }
    }
    let base = common ?? []
    let basePath = base.joined(separator: "/")

    var folderCounts: [String: Int] = [:]
    var files: [LibraryAsset] = []
    for asset in primary.value {
        guard let parts = components(asset) else { continue }
        let remainder = Array(parts.dropFirst(base.count))
        if remainder.count >= 2 {
            folderCounts[remainder[0], default: 0] += 1
        } else if remainder.count == 1 {
            files.append(asset)
        }
    }
    let folders = folderCounts.map {
        AuthorFolderItem(id: "\(root.id)|\(basePath)|\($0.key)", name: $0.key, count: $0.value)
    }
    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

    return AuthorFolderSnapshot(root: root, basePath: basePath, folders: folders, files: files)
}
/// 作者头像优先用作者封面/头像，没有时从该作者第一部作品的封面取。
struct AuthorAvatarView: View {
    let author: LibraryAuthor
    var size: CGFloat = 38

    @EnvironmentObject private var model: AppModel
    @StateObject private var thumbs = ThumbnailLoader()
    @State private var fallbackAssetId: String?

    var body: some View {
        Group {
            if let id = author.avatarAssetId ?? author.coverAssetId, let image = thumbs.images[id] {
                Image(uiImage: image).resizable().scaledToFill()
            } else if let id = fallbackAssetId, let image = thumbs.images[id] {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [.accentColor.opacity(0.85), .accentColor.opacity(0.45)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Text(String(author.name.prefix(1)))
                        .font(.headline)
                        .foregroundStyle(.white)
                }
            }
        }
        .task(id: author.id) { await load() }
    }

    private func load() async {
        guard let client = model.apiClient else { return }
        if let id = author.avatarAssetId ?? author.coverAssetId,
           await thumbs.image(assetId: id, client: client) != nil {
            return
        }
        guard let assets = try? await client.libraryAssets(filter: "all", authorId: author.id, limit: 1),
              let first = assets.first else { return }
        let id = first.thumbnailAssetId ?? first.id
        fallbackAssetId = id
        _ = await thumbs.image(assetId: id, client: client)
    }
}
/// 创作者分类大厅二级内存高速缓存：Stale-While-Revalidate，点击分类瞬间 0ms 呈现，后台异步静默更新
final class CreatorDataCache {
    static let shared = CreatorDataCache()
    private let lock = NSLock()
    private var categoryChildren: [String: [LibraryCategory]] = [:]
    private var categoryAuthors: [String: [LibraryAuthor]] = [:]

    func getCached(categoryId: String?) -> (children: [LibraryCategory]?, authors: [LibraryAuthor]?) {
        let key = categoryId ?? "__all__"
        lock.lock()
        defer { lock.unlock() }
        return (categoryChildren[key], categoryAuthors[key])
    }

    func setCached(categoryId: String?, children: [LibraryCategory], authors: [LibraryAuthor]) {
        let key = categoryId ?? "__all__"
        lock.lock()
        defer { lock.unlock() }
        categoryChildren[key] = children
        categoryAuthors[key] = authors
    }
}

/// 单个分类页：子分类递归进入，作者列表在下方；系统返回键自动回到上一级。
struct CreatorCategoryView: View {
    let category: LibraryCategory?

    @EnvironmentObject private var model: AppModel
    @State private var children: [LibraryCategory] = []
    @State private var authors: [LibraryAuthor] = []
    @State private var loading = false
    @State private var errorText = ""
    @State private var searchText = ""
    @State private var sortByMedia = true
    @AppStorage("pml.authors.cardLayout") private var cardLayout = "grid"

    init(category: LibraryCategory?) {
        self.category = category
        let cached = CreatorDataCache.shared.getCached(categoryId: category?.id)
        _children = State(initialValue: cached.children ?? [])
        _authors = State(initialValue: cached.authors ?? [])
    }

    private var displayedAuthors: [LibraryAuthor] {
        let filtered = searchText.isEmpty
            ? authors
            : authors.filter {
                $0.name.localizedCaseInsensitiveContains(searchText)
                    || $0.aliases.contains(where: { $0.localizedCaseInsensitiveContains(searchText) })
            }
        return filtered.sorted {
            sortByMedia ? $0.mediaCount > $1.mediaCount
                        : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private var topCreatorIds: Set<String> {
        let pool = authors.filter { $0.mediaCount > 0 }.sorted { $0.mediaCount > $1.mediaCount }
        let cutoff = max(1, Int(ceil(Double(pool.count) * 0.1)))
        return Set(pool.prefix(cutoff).map(\.id))
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if loading && children.isEmpty && authors.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("加载中…").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 30)
                }

                if !children.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("子分类")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(children) { child in
                            NavigationLink {
                                CreatorCategoryView(category: child)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "folder.fill").foregroundStyle(.tint)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(pmlDisplayName(child.name))
                                        Text("\(child.authorCount) 位创作者 · \(child.mediaCount) 项")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(12)
                                .background(
                                    Color(.secondarySystemBackground),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !displayedAuthors.isEmpty {
                    if cardLayout == "list" {
                        LazyVStack(spacing: 14) {
                            ForEach(displayedAuthors) { author in
                                cardLink(author, bannerHeight: 190)
                            }
                        }
                    } else {
                        LazyVGrid(
                            columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                            spacing: 14
                        ) {
                            ForEach(displayedAuthors) { author in
                                cardLink(author, bannerHeight: 108)
                            }
                        }
                    }
                }

                if !loading && children.isEmpty && displayedAuthors.isEmpty && errorText.isEmpty {
                    Text("无内容").foregroundStyle(.secondary).padding(.top, 20)
                }
                if !errorText.isEmpty {
                    Text(errorText).font(.footnote).foregroundStyle(.red)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .navigationTitle(pmlDisplayName(category?.name ?? "全部创作者"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索创作者")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 12) {
                    if !displayedAuthors.isEmpty {
                        Button {
                            cardLayout = cardLayout == "grid" ? "list" : "grid"
                        } label: {
                            Image(systemName: cardLayout == "grid" ? "list.bullet" : "square.grid.2x2")
                        }
                        .accessibilityLabel(cardLayout == "grid" ? "切换为单列" : "切换为双列")
                    }
                    Menu {
                        Picker("排序", selection: $sortByMedia) {
                            Text("作品数").tag(true)
                            Text("名称").tag(false)
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                    }
                }
            }
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private func cardLink(_ author: LibraryAuthor, bannerHeight: CGFloat) -> some View {
        NavigationLink {
            AuthorProfileView(author: author)
        } label: {
            AuthorShowcaseCard(
                author: author,
                bannerHeight: bannerHeight,
                isTopCreator: topCreatorIds.contains(author.id)
            )
        }
        .buttonStyle(.plain)
    }

    private func load() async {
        guard let client = model.apiClient else { return }
        if children.isEmpty && authors.isEmpty {
            loading = true
        }
        errorText = ""
        do {
            async let fetchedChildren: [LibraryCategory] = {
                if let category {
                    return (try? await client.libraryCategories(parentId: category.id, filter: "all")) ?? []
                } else {
                    return []
                }
            }()
            async let fetchedAuthors: [LibraryAuthor] = client.libraryAuthors(categoryId: category?.id, filter: "all")

            let (newChildren, newAuthors) = try await (fetchedChildren, fetchedAuthors)
            self.children = newChildren
            self.authors = newAuthors
            CreatorDataCache.shared.setCached(categoryId: category?.id, children: newChildren, authors: newAuthors)
        } catch {
            if !pmlIsCancellation(error) {
                errorText = error.localizedDescription
            }
        }
        loading = false
    }
}

/// 作者作品的真实目录层级：根目录 → 文件夹 → … → 文件。
struct AuthorFolderView: View {
    let author: LibraryAuthor
    let allAssets: [LibraryAsset]
    let root: LibraryRoot
    let relativePath: String

    @EnvironmentObject private var model: AppModel
    @State private var preview: PreviewItem?
    @State private var errorText = ""

    private struct Folder: Identifiable {
        let id: String
        let name: String
        let count: Int
    }

    private var currentPrefix: String {
        relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private var folders: [Folder] {
        var counts: [String: Int] = [:]
        for asset in matchingAssets {
            guard let remainder = remainderPath(asset), !remainder.isEmpty else { continue }
            if let slash = remainder.firstIndex(of: "/") {
                let name = String(remainder[..<slash])
                counts[name, default: 0] += 1
            }
        }
        return counts.map { key, value in
            Folder(id: "\(root.id)|\(currentPrefix)|\(key)", name: key, count: value)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var files: [LibraryAsset] {
        matchingAssets.filter { remainderPath($0)?.contains("/") == false }
            .sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
    }

    private var matchingAssets: [LibraryAsset] {
        allAssets.filter { $0.rootId == root.id }
    }

    var body: some View {
        List {
            if folders.isEmpty && files.isEmpty {
                Text("无文件").foregroundStyle(.secondary)
            }

            if !folders.isEmpty {
                Section("文件夹") {
                    ForEach(folders) { folder in
                        NavigationLink {
                            AuthorFolderView(
                                author: author,
                                allAssets: allAssets,
                                root: root,
                                relativePath: join(currentPrefix, folder.name)
                            )
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "folder.fill").foregroundStyle(.tint)
                                Text(pmlDisplayName(folder.name))
                                Spacer()
                                Text("\(folder.count)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            if !files.isEmpty {
                Section("文件") {
                    ForEach(files) { asset in
                        Button {
                            Task { await open(asset) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: asset.mediaType == "video" ? "play.rectangle.fill" : "photo.fill")
                                    .foregroundStyle(.secondary)
                                Text(asset.fileName).lineLimit(1)
                            }
                        }
                    }
                }
            }

            if !errorText.isEmpty {
                Text(errorText).font(.footnote).foregroundStyle(.red)
            }
        }
        .navigationTitle(currentPrefix.isEmpty ? root.kindLabel : pmlDisplayName(String(currentPrefix.split(separator: "/").last ?? "")))
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(item: $preview) { item in
            if item.isVideo {
                GestureVideoPlayerSheet(
                    url: item.url,
                    title: item.title,
                    assetId: item.assetId,
                    startAt: item.startAt,
                    fallbackURL: item.fallbackURL,
                    sourceLabel: item.sourceLabel,
                    remotePath: item.remotePath
                )
                .environmentObject(model)
            } else {
                ImageViewerSheet(url: item.url)
            }
        }
    }

    private func remainderPath(_ asset: LibraryAsset) -> String? {
        let base = root.remotePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let full = asset.remotePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard full.hasPrefix(base) else { return nil }
        var rel = String(full.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !currentPrefix.isEmpty {
            guard rel == currentPrefix || rel.hasPrefix(currentPrefix + "/") else { return nil }
            rel = String(rel.dropFirst(currentPrefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        return rel
    }

    private func join(_ lhs: String, _ rhs: String) -> String {
        lhs.isEmpty ? rhs : "\(lhs)/\(rhs)"
    }

    private func open(_ asset: LibraryAsset) async {
        guard let source = await model.playbackSource(assetId: asset.id, remotePath: asset.remotePath) else {
            errorText = "无法获取播放地址"
            return
        }
        preview = PreviewItem(
            url: source.url,
            isVideo: asset.mediaType == "video",
            assetId: asset.id,
            title: asset.fileName,
            fallbackURL: source.fallbackURL,
            sourceLabel: source.label,
            remotePath: asset.remotePath
        )
    }
}

// MARK: - V/P 作品流

enum SmartWorksFeedSource {
    case creator(authorId: String, studio: String?)
    case collection(albumId: String, channel: String?)
}

struct SmartWorksFeedView: View {
    let source: SmartWorksFeedSource
    let coverActionLabel: String?
    let secondaryCoverActionLabel: String?
    let onSetCover: ((String) -> Void)?
    let onSetSecondaryCover: ((String) -> Void)?

    @EnvironmentObject private var model: AppModel
    @State private var page = SmartWorksPage()
    @State private var filter = "all"
    @State private var selectedGroup: String?
    @State private var sort = "recent"
    @State private var loading = false
    @State private var loadingMore = false
    @State private var errorText = ""
    @State private var selectedAlbum: SmartWorkItem?
    @State private var playingVideo: V2VideoPlayPayload?
    @State private var comicTarget: ComicArchiveTarget?

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            filterBar
            if page.groups.count > 1 { groupBar }
            if !errorText.isEmpty {
                Text(errorText).font(.footnote).foregroundStyle(.red)
            }
            if loading && page.items.isEmpty && page.archives.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("加载作品流…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 28)
            } else if filter == "archive" {
                archiveSection
                if page.hasMore {
                    Button {
                        Task { await loadMore() }
                    } label: {
                        HStack(spacing: 8) {
                            if loadingMore { ProgressView() }
                            Text(loadingMore ? "加载中…" : "加载更多")
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .pmlGlassCard(cornerRadius: 14)
                    }
                    .buttonStyle(.plain)
                    .disabled(loadingMore)
                }
            } else if page.items.isEmpty {
                ContentUnavailableView("暂无作品", systemImage: "square.dashed", description: Text("当前筛选下没有作品"))
            } else {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(page.items) { item in
                        workCard(item)
                    }
                }
                if page.hasMore {
                    Button {
                        Task { await loadMore() }
                    } label: {
                        HStack(spacing: 8) {
                            if loadingMore { ProgressView() }
                            Text(loadingMore ? "加载中…" : "加载更多")
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .pmlGlassCard(cornerRadius: 14)
                    }
                    .buttonStyle(.plain)
                    .disabled(loadingMore)
                }
            }
        }
        .task(id: sourceKey) { await reload() }
        .onChange(of: filter) { _, _ in Task { await reload() } }
        .onChange(of: selectedGroup) { _, _ in Task { await reload() } }
        .onChange(of: sort) { _, _ in Task { await reload() } }
        .sheet(item: $selectedAlbum) { album in
            WorkAlbumDetailSheet(
                album: album,
                coverActionLabel: coverActionLabel,
                secondaryCoverActionLabel: secondaryCoverActionLabel,
                onPlayVideo: { video, playlist in
                    Task { await play(video: video, playlist: playlist) }
                },
                onSetCover: { assetId in
                    onSetCover?(assetId)
                    Task { await reload() }
                },
                onSetSecondaryCover: { assetId in
                    onSetSecondaryCover?(assetId)
                    Task { await reload() }
                }
            )
            .environmentObject(model)
        }
        .fullScreenCover(item: $playingVideo) { payload in
            GestureVideoPlayerSheet(
                url: payload.url,
                title: payload.title,
                assetId: payload.assetId,
                playlist: payload.playlist,
                playlistIndex: payload.playlistIndex,
                fallbackURL: payload.fallbackURL,
                sourceLabel: payload.sourceLabel,
                remotePath: payload.remotePath
            )
            .id(payload.id)
            .environmentObject(model)
        }
        .fullScreenCover(item: $comicTarget) { target in
            ComicReaderView(target: target).environmentObject(model)
        }
    }

    private var sourceKey: String {
        switch source {
        case let .creator(authorId, studio): return "creator|" + authorId + "|" + (studio ?? "")
        case let .collection(albumId, channel): return "collection|" + albumId + "|" + (channel ?? "")
        }
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    filterPill("全部", value: "all", count: page.stats.totalWorks)
                    filterPill("单视频", value: "video", count: page.stats.singleVideoCount)
                    filterPill("专辑", value: "album", count: page.stats.albumCount)
                    filterPill("含图集", value: "image", count: page.stats.totalImageCount)
                    if !page.archives.isEmpty {
                        filterPill("压缩包", value: "archive", count: page.stats.archiveCount)
                    }
                }
                .padding(.vertical, 2)
            }
            Menu {
                Picker("排序", selection: $sort) {
                    Text("最近更新").tag("recent")
                    Text("体积").tag("size")
                    Text("视频数").tag("videos")
                    Text("图片数").tag("images")
                    Text("名称").tag("name")
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
            }
            .accessibilityLabel("作品排序")
            Button {
                Task { await playRandom() }
            } label: {
                Image(systemName: "shuffle")
            }
            .accessibilityLabel("随机刷片")
        }
    }

    private var groupBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                V2FilterPill(title: "全部大包", count: Int64(page.items.count), isSelected: selectedGroup == nil) {
                    selectedGroup = nil
                }
                ForEach(page.groups) { group in
                    V2FilterPill(title: group.name, count: Int64(group.count), isSelected: selectedGroup == group.name) {
                        selectedGroup = group.name
                    }
                }
            }
        }
    }

    private func filterPill(_ title: String, value: String, count: Int) -> some View {
        V2FilterPill(title: title, count: Int64(count), isSelected: filter == value) {
            filter = value
        }
    }

    @ViewBuilder
    private func workCard(_ item: SmartWorkItem) -> some View {
        if item.kind == "video" {
            Button {
                if let video = item.primaryVideo ?? item.videos.first {
                    Task { await play(video: video, playlist: page.allVideos.isEmpty ? item.videos : page.allVideos) }
                }
            } label: {
                SmartWorkVideoCard(item: item, client: model.apiClient)
            }
            .buttonStyle(.plain)
            .contextMenu { coverMenu(for: item.primaryVideo ?? item.videos.first) }
        } else {
            Button { selectedAlbum = item } label: {
                SmartWorkAlbumCard(item: item, client: model.apiClient)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func coverMenu(for video: SmartWorkMediaItem?) -> some View {
        if let video, let label = coverActionLabel, let onSetCover {
            Button { onSetCover(video.assetId) } label: {
                Label(label, systemImage: "person.crop.circle")
            }
        }
        if let video, let label = secondaryCoverActionLabel, let onSetSecondaryCover {
            Button { onSetSecondaryCover(video.assetId) } label: {
                Label(label, systemImage: "photo.artframe")
            }
        }
    }

    private var archiveSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("压缩包").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(page.archives) { archive in
                Button {
                    comicTarget = ComicArchiveTarget(id: archive.assetId, title: archive.displayTitle.isEmpty ? archive.name : archive.displayTitle)
                } label: {
                    HStack(spacing: 10) {
                        AssetThumbnailView(assetId: archive.thumbnailAssetId ?? archive.assetId, contentMode: .fill) {
                            Image(systemName: "archivebox.fill").foregroundStyle(.secondary)
                        }
                        .frame(width: 72, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        Text(archive.displayTitle.isEmpty ? archive.name : archive.displayTitle)
                            .lineLimit(2)
                        Spacer()
                        Text(PMLFormatters.bytes(archive.sizeBytes)).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(9)
                    .pmlGlassCard(cornerRadius: 12)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func reload() async {
        loading = true
        errorText = ""
        defer { loading = false }
        do {
            page = try await request(offset: 0)
        } catch {
            if !pmlIsCancellation(error) { errorText = error.localizedDescription }
        }
    }

    private func loadMore() async {
        guard !loadingMore else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let next = try await request(offset: page.items.count)
            page = SmartWorksPage(
                items: page.items + next.items,
                total: next.total,
                hasMore: next.hasMore,
                groups: next.groups.isEmpty ? page.groups : next.groups,
                archives: next.archives.isEmpty ? page.archives : next.archives,
                allVideos: next.allVideos.isEmpty ? page.allVideos : next.allVideos,
                stats: next.stats
            )
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func request(offset: Int) async throws -> SmartWorksPage {
        guard let client = model.apiClient else { return SmartWorksPage() }
        switch source {
        case let .creator(authorId, studio):
            return try await client.browseCreatorWorks(
                authorId: authorId,
                studio: studio,
                filter: filter,
                group: selectedGroup,
                sort: sort,
                offset: offset
            )
        case let .collection(albumId, channel):
            return try await client.browseCollectionWorks(
                albumId: albumId,
                channel: channel,
                filter: filter,
                group: selectedGroup,
                sort: sort,
                offset: offset
            )
        }
    }

    private func playRandom() async {
        let videos = page.allVideos.shuffled()
        guard let first = videos.first else { return }
        await play(video: first, playlist: videos)
    }

    private func play(video: SmartWorkMediaItem, playlist: [SmartWorkMediaItem]) async {
        guard let source = await model.playbackSource(assetId: video.assetId, remotePath: video.remotePath) else {
            errorText = model.playbackError ?? "无法解析视频直链"
            return
        }
        let entries = playlist.map {
            VideoPlaylistItem(id: $0.assetId, title: $0.displayTitle.isEmpty ? $0.name : $0.displayTitle, assetId: $0.assetId, remotePath: $0.remotePath)
        }
        playingVideo = V2VideoPlayPayload(
            url: source.url,
            title: video.displayTitle.isEmpty ? video.name : video.displayTitle,
            assetId: video.assetId,
            playlist: entries,
            playlistIndex: playlist.firstIndex(where: { $0.assetId == video.assetId }),
            fallbackURL: source.fallbackURL,
            sourceLabel: source.label,
            remotePath: video.remotePath
        )
    }
}

private struct SmartWorkVideoCard: View {
    let item: SmartWorkItem
    let client: PMLAPIClient?

    private var video: SmartWorkMediaItem? { item.primaryVideo ?? item.videos.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .bottomTrailing) {
                AssetThumbnailView(assetId: video?.thumbnailAssetId ?? item.coverAssetId ?? item.previewAssetIds.first, contentMode: .fill) {
                    Rectangle().fill(Color.secondary.opacity(0.14))
                }
                .frame(height: 104)
                .frame(maxWidth: .infinity)
                .clipped()
                Image(systemName: "play.fill")
                    .foregroundStyle(.white)
                    .padding(8)
                    .background(.black.opacity(0.55), in: Circle())
                    .padding(8)
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            Text(item.title).font(.subheadline.weight(.medium)).lineLimit(2)
            HStack {
                Text("单视频").font(.caption2.weight(.semibold)).foregroundStyle(.tint)
                Spacer()
                Text(PMLFormatters.bytes(item.totalSizeBytes)).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .pmlGlassCard(cornerRadius: 15)
    }
}

private struct SmartWorkAlbumCard: View {
    let item: SmartWorkItem
    let client: PMLAPIClient?

    private var ids: [String] {
        let values = item.previewAssetIds + [item.coverAssetId].compactMap { $0 }
        return Array(values.filter { !$0.isEmpty }.prefix(4))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .bottomTrailing) {
                preview
                    .frame(height: 104)
                    .frame(maxWidth: .infinity)
                    .clipped()
                Text("\(item.videoCount)V · \(item.imageCount)P")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.65), in: Capsule())
                    .padding(7)
            }
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            Text(item.title).font(.subheadline.weight(.medium)).lineLimit(2)
            Text(PMLFormatters.bytes(item.totalSizeBytes)).font(.caption2).foregroundStyle(.secondary)
        }
        .padding(8)
        .pmlGlassCard(cornerRadius: 15)
    }

    @ViewBuilder
    private var preview: some View {
        if ids.count >= 4 {
            VStack(spacing: 1) {
                HStack(spacing: 1) { thumb(ids[0]); thumb(ids[1]) }
                HStack(spacing: 1) { thumb(ids[2]); thumb(ids[3]) }
            }
        } else if ids.count >= 2 {
            HStack(spacing: 1) { thumb(ids[0]); thumb(ids[1]) }
        } else if let id = ids.first {
            thumb(id)
        } else {
            Color.secondary.opacity(0.14)
        }
    }

    private func thumb(_ id: String) -> some View {
        CachedImageView(url: client?.v2CoverURL(assetId: id), contentMode: .fill, minHeight: 52, maxPixel: 420)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
    }
}
