import Foundation
import SwiftUI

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
