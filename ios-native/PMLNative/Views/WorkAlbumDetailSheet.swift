import SwiftUI

struct WorkAlbumDetailSheet: View {
    let album: SmartWorkItem
    let coverActionLabel: String?
    let secondaryCoverActionLabel: String?
    let onPlayVideo: (SmartWorkMediaItem, [SmartWorkMediaItem]) -> Void
    let onSetCover: ((String) -> Void)?
    let onSetSecondaryCover: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    @State private var selectedTab: MediaTab = .all
    @State private var imageViewerContext: ImageViewerContext?

    init(
        album: SmartWorkItem,
        coverActionLabel: String? = nil,
        secondaryCoverActionLabel: String? = nil,
        onPlayVideo: @escaping (SmartWorkMediaItem, [SmartWorkMediaItem]) -> Void,
        onSetCover: ((String) -> Void)? = nil,
        onSetSecondaryCover: ((String) -> Void)? = nil
    ) {
        self.album = album
        self.coverActionLabel = coverActionLabel
        self.secondaryCoverActionLabel = secondaryCoverActionLabel
        self.onPlayVideo = onPlayVideo
        self.onSetCover = onSetCover
        self.onSetSecondaryCover = onSetSecondaryCover
    }

    private enum MediaTab: String, CaseIterable, Identifiable {
        case all
        case video
        case image

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: return "全部"
            case .video: return "视频"
            case .image: return "图片"
            }
        }
    }

    private var videos: [SmartWorkMediaItem] {
        if !album.videos.isEmpty { return album.videos }
        if let primary = album.primaryVideo { return [primary] }
        return []
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    actionButtons
                    Picker("媒体", selection: $selectedTab) {
                        ForEach(MediaTab.allCases) { tab in
                            Text(tab.title).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)

                    mediaContent
                }
                .padding(20)
            }
            .navigationTitle("专辑详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .fullScreenCover(item: $imageViewerContext) { context in
            ImageViewer(context: context)
                .environmentObject(model)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            AssetThumbnailView(assetId: album.coverAssetId, contentMode: .fill) {
                Image(systemName: "square.stack.3d.up")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.secondary.opacity(0.12))
            }
            .frame(width: 112, height: 112)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                Text(album.title.isEmpty ? "未命名专辑" : album.title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(3)
                if let group = album.groupName, !group.isEmpty {
                    Text(group)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .foregroundStyle(.tint)
                }
                Text(album.videoCount.description + "V · " + album.imageCount.description + "P")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
                    .foregroundStyle(.secondary)
                Text(ByteCountFormatter.string(fromByteCount: album.totalSizeBytes, countStyle: .file))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        HStack(spacing: 10) {
            if let first = videos.first {
                Button {
                    onPlayVideo(first, videos)
                } label: {
                    Label("连播全部视频", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            if !album.images.isEmpty {
                Button {
                    openImages(startingAt: 0)
                } label: {
                    Label("沉浸看图集", systemImage: "photo.on.rectangle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    @ViewBuilder
    private var mediaContent: some View {
        switch selectedTab {
        case .all:
            if !videos.isEmpty { videoSection }
            if !album.images.isEmpty { imageSection }
            if videos.isEmpty && album.images.isEmpty { emptyState }
        case .video:
            if videos.isEmpty { emptyState } else { videoSection }
        case .image:
            if album.images.isEmpty { emptyState } else { imageSection }
        }
    }

    private var videoSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("视频")
                .font(.headline)
            LazyVStack(spacing: 10) {
                ForEach(videos) { video in
                    Button {
                        onPlayVideo(video, videos)
                    } label: {
                        videoCard(video)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { coverMenu(for: video) }
                }
            }
        }
    }

    private var imageSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("图片")
                .font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 105, maximum: 160), spacing: 9)], spacing: 9) {
                ForEach(Array(album.images.enumerated()), id: \.element.id) { index, image in
                    Button {
                        openImages(startingAt: index)
                    } label: {
                        AssetThumbnailView(assetId: image.thumbnailAssetId ?? image.assetId, contentMode: .fill) {
                            Rectangle().fill(Color.secondary.opacity(0.14))
                        }
                        .frame(height: 138)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .contextMenu { coverMenu(for: image) }
                }
            }
        }
    }

    private func videoCard(_ video: SmartWorkMediaItem) -> some View {
        HStack(spacing: 12) {
            AssetThumbnailView(assetId: video.thumbnailAssetId ?? video.assetId, contentMode: .fill) {
                Rectangle().fill(Color.secondary.opacity(0.14))
                    .overlay { Image(systemName: "video").foregroundStyle(.secondary) }
            }
            .frame(width: 152, height: 86)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 5) {
                Text(video.displayTitle.isEmpty ? video.name : video.displayTitle)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                if let duration = video.durationSec, duration > 0 {
                    Text(formatDuration(duration))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(ByteCountFormatter.string(fromByteCount: video.sizeBytes, countStyle: .file))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "play.circle.fill")
                .font(.title2)
                .foregroundStyle(.tint)
        }
        .padding(10)
        .pmlGlassCard(cornerRadius: 16)
    }

    private var emptyState: some View {
        ContentUnavailableView("暂无媒体", systemImage: "square.dashed", description: Text("该专辑暂时没有可展示的内容"))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 30)
    }

    @ViewBuilder
    private func coverMenu(for item: SmartWorkMediaItem) -> some View {
        if let label = coverActionLabel, let onSetCover {
            Button {
                onSetCover(item.assetId)
            } label: {
                Label(label, systemImage: "person.crop.circle")
            }
        }
        if let label = secondaryCoverActionLabel, let onSetSecondaryCover {
            Button {
                onSetSecondaryCover(item.assetId)
            } label: {
                Label(label, systemImage: "photo.fill")
            }
        }
    }

    private func openImages(startingAt index: Int) {
        let entries = album.images.map { item in
            RemoteBrowserEntry(
                path: item.remotePath,
                name: item.name,
                isDirectory: false,
                sizeBytes: item.sizeBytes,
                modifiedAt: nil,
                etag: nil,
                assetId: item.assetId,
                mediaType: item.mediaType,
                thumbnailSource: nil,
                coverAssetId: item.thumbnailAssetId,
                durationSeconds: item.durationSec.map { Int64($0.rounded()) },
                progressSeconds: nil
            )
        }
        guard !entries.isEmpty else { return }
        imageViewerContext = ImageViewerContext(entries: entries, startIndex: min(index, entries.count - 1))
    }

    private func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let remainder = total % 60
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, remainder) }
        return String(format: "%02d:%02d", minutes, remainder)
    }
}
