import SwiftUI

private enum HistoryCategoryTab: String, CaseIterable, Identifiable {
    case movies = "影视库"
    case comics = "漫画"
    case galleries = "图集"
    case media = "媒体库"

    var id: String { rawValue }
}

struct HistoryView: View {
    @EnvironmentObject private var model: AppModel

    @State private var activeTab: HistoryCategoryTab = .movies
    @State private var movieItems: [MoviePlaybackHistoryItem] = []
    @State private var comicItems: [ComicWorkItem] = []
    @State private var galleryItems: [GalleryHistoryItem] = []
    @State private var mediaItems: [PlaybackHistoryItem] = []

    @State private var loading = false
    @State private var errorText = ""
    @State private var preview: PreviewItem?
    @State private var selectedMovie: MoviePlaybackHistoryItem?
    @StateObject private var thumbs = ThumbnailLoader()

    var body: some View {
        VStack(spacing: 0) {
            Picker("历史分类", selection: $activeTab) {
                ForEach(HistoryCategoryTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            List {
                switch activeTab {
                case .movies:
                    moviesSection
                case .comics:
                    comicsSection
                case .galleries:
                    galleriesSection
                case .media:
                    mediaSection
                }

                if !errorText.isEmpty {
                    Text(errorText).font(.footnote).foregroundStyle(.red)
                }
            }
            .listStyle(.plain)
            .refreshable { await load() }
        }
        .navigationTitle("播放与阅读记录")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if canClearCurrent {
                    Button(role: .destructive) {
                        Task { await clearCurrent() }
                    } label: {
                        Image(systemName: "trash")
                    }
                }
            }
        }
        .task { await load() }
        .sheet(item: $selectedMovie) { movie in
            MovieDetailSheet(
                number: movie.number,
                assetId: movie.assetId,
                fileName: movie.fileName,
                remotePath: movie.remotePath,
                onPlay: { targetId in
                    selectedMovie = nil
                    Task {
                        try? await Task.sleep(nanoseconds: 420_000_000)
                        await playMovie(assetId: targetId, title: movie.displayTitle, remotePath: movie.remotePath, startAt: movie.positionSeconds)
                    }
                }
            )
            .environmentObject(model)
        }
        .fullScreenCover(item: $preview) { item in
            if item.isVideo {
                GestureVideoPlayerSheet(
                    url: item.url,
                    title: item.title,
                    assetId: item.assetId,
                    startAt: item.startAt, fallbackURL: item.fallbackURL, sourceLabel: item.sourceLabel, remotePath: item.remotePath
                )
                .environmentObject(model)
            } else {
                ImageViewerSheet(url: item.url)
            }
        }
    }

    private var canClearCurrent: Bool {
        switch activeTab {
        case .movies: return !movieItems.isEmpty
        case .media: return !mediaItems.isEmpty
        case .galleries: return !galleryItems.isEmpty
        case .comics: return false
        }
    }

    @ViewBuilder
    private var moviesSection: some View {
        if movieItems.isEmpty && !loading {
            Text("暂无影视播放记录").foregroundStyle(.secondary)
        } else {
            ForEach(movieItems) { item in
                Button {
                    selectedMovie = item
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(.quaternary.opacity(0.35))
                            if let cover = item.coverUrl, let url = model.proxyScraperImageURL(rawUrl: cover) {
                                CachedImageView(url: url, contentMode: .fill, minHeight: 0, maxPixel: 240)
                            } else {
                                Image(systemName: "film").foregroundStyle(.tint)
                            }
                        }
                        .frame(width: 72, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(item.number) · \(item.displayTitle)").lineLimit(1)
                            HStack(spacing: 8) {
                                Text(pmlFormatTime(Int64(item.positionSeconds)))
                                if let dur = item.durationSeconds, dur > 0 {
                                    Text("/ \(pmlFormatTime(dur))")
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 2)
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private var comicsSection: some View {
        if comicItems.isEmpty && !loading {
            Text("暂无漫画阅读记录").foregroundStyle(.secondary)
        } else {
            ForEach(comicItems) { item in
                NavigationLink {
                    ComicLibraryView()
                        .environmentObject(model)
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(.quaternary.opacity(0.35))
                            Image(systemName: "book.closed.fill").foregroundStyle(.tint)
                        }
                        .frame(width: 46, height: 46)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.displayTitle).lineLimit(1)
                            Text("\(item.lastReadVolumeLabel ?? "最近阅读") · 第 \((item.readPage ?? 0) + 1) 页")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    @ViewBuilder
    private var galleriesSection: some View {
        if galleryItems.isEmpty && !loading {
            Text("暂无图集浏览记录").foregroundStyle(.secondary)
        } else {
            ForEach(galleryItems) { item in
                NavigationLink {
                    GalleriesView()
                        .environmentObject(model)
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(.quaternary.opacity(0.35))
                            if let coverId = item.coverAssetId, let image = thumbs.images[coverId] {
                                Image(uiImage: image).resizable().scaledToFill()
                            } else {
                                Image(systemName: "photo.on.rectangle.angled").foregroundStyle(.tint)
                            }
                        }
                        .frame(width: 46, height: 46)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .task {
                            if let coverId = item.coverAssetId {
                                await thumbs.image(assetId: coverId, client: model.apiClient)
                            }
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title).lineLimit(1)
                            Text("第 \(item.pageIndex + 1) / \(max(item.totalPages, 1)) 页")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    @ViewBuilder
    private var mediaSection: some View {
        if mediaItems.isEmpty && !loading {
            Text("暂无媒体播放记录").foregroundStyle(.secondary)
        } else {
            ForEach(mediaItems) { item in
                Button {
                    Task { await open(item) }
                } label: {
                    row(item)
                }
                .buttonStyle(.plain)
                .task {
                    await thumbs.image(assetId: item.asset.thumbnailAssetId ?? item.asset.id, client: model.apiClient)
                }
            }
        }
    }

    private func row(_ item: PlaybackHistoryItem) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(.quaternary.opacity(0.35))
                if let image = thumbs.images[item.asset.thumbnailAssetId ?? item.asset.id] {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: item.asset.mediaType == "video" ? "play.rectangle.fill" : "photo.fill")
                        .foregroundStyle(.tint)
                }
            }
            .frame(width: 46, height: 46)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(item.asset.fileName).lineLimit(1)
                HStack(spacing: 8) {
                    Text(pmlFormatTime(Int64(item.positionSeconds)))
                    if let author = item.asset.authorName, !author.isEmpty {
                        Text(author)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    private func load() async {
        guard let client = model.apiClient else { return }
        loading = true
        errorText = ""
        do {
            async let moviesReq = client.moviePlaybackHistory(limit: 100)
            async let comicsReq = client.listContinueReadingComics(limit: 50)
            async let galleriesReq = client.galleryHistory(limit: 100)
            async let mediaReq = client.playbackHistory(limit: 100)
            let (m, c, g, v) = try await (moviesReq, comicsReq, galleriesReq, mediaReq)
            movieItems = m
            comicItems = c
            galleryItems = g
            mediaItems = v
        } catch {
            errorText = error.localizedDescription
        }
        loading = false
    }

    private func open(_ item: PlaybackHistoryItem) async {
        await playMovie(
            assetId: item.asset.id,
            title: item.asset.fileName,
            remotePath: item.asset.remotePath,
            startAt: item.positionSeconds
        )
    }

    private func playMovie(assetId: String, title: String, remotePath: String, startAt: Double) async {
        guard let source = await model.playbackSource(assetId: assetId, remotePath: remotePath) else { return }
        preview = PreviewItem(
            url: source.url,
            isVideo: true,
            startAt: startAt,
            assetId: assetId,
            title: title,
            fallbackURL: source.fallbackURL,
            sourceLabel: source.label,
            remotePath: remotePath
        )
    }

    private func clearCurrent() async {
        guard let client = model.apiClient else { return }
        if activeTab == .galleries {
            try? await client.clearGalleryHistory()
        } else {
            try? await client.clearPlaybackHistory()
        }
        await load()
    }
}
