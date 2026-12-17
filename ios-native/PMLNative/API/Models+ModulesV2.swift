import Foundation

// MARK: - V3 多模块配置与扫描

struct LibraryModuleInfo: Decodable, Identifiable, Hashable {
    let id: String
    let kind: String
    let name: String
    let remotePath: String
    let remotePaths: [String]
    let enabled: Bool
    let sortOrder: Int64
    let lastScannedAt: Int64?
    let assetCount: Int64
    let totalBytes: Int64
    let entityCount: Int64

    private enum CodingKeys: String, CodingKey {
        case id, kind, name, remotePath, remotePaths, enabled, sortOrder, lastScannedAt
        case assetCount, totalBytes, entityCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(String.self, forKey: .kind)
        name = try c.decode(String.self, forKey: .name)
        let primary = try c.decode(String.self, forKey: .remotePath)
        remotePath = primary
        remotePaths = try c.decodeIfPresent([String].self, forKey: .remotePaths) ?? [primary]
        enabled = try c.decode(Bool.self, forKey: .enabled)
        sortOrder = try c.decode(Int64.self, forKey: .sortOrder)
        lastScannedAt = try c.decodeIfPresent(Int64.self, forKey: .lastScannedAt)
        assetCount = try c.decode(Int64.self, forKey: .assetCount)
        totalBytes = try c.decode(Int64.self, forKey: .totalBytes)
        entityCount = try c.decode(Int64.self, forKey: .entityCount)
    }

    var allPaths: [String] {
        (remotePaths.isEmpty ? [remotePath] : remotePaths).filter { !$0.isEmpty }
    }

    var kindLabel: String {
        switch kind {
        case "movies": return "影视库"
        case "creators": return "创作者"
        case "collections": return "专题合集"
        case "galleries": return "写真图集"
        case "comics": return "漫画库"
        default: return kind
        }
    }

    var entityUnitLabel: String {
        switch kind {
        case "movies": return "部影片"
        case "creators": return "位创作者"
        case "collections": return "个合集"
        case "galleries": return "套图集"
        case "comics": return "本漫画"
        default: return "项"
        }
    }

    var symbol: String {
        switch kind {
        case "movies": return "film.stack.fill"
        case "creators": return "person.2.fill"
        case "collections": return "square.stack.3d.up.fill"
        case "galleries": return "photo.on.rectangle.angled"
        case "comics": return "book.closed.fill"
        default: return "folder.fill"
        }
    }
}

struct ModuleRebuildSummary: Decodable {
    let moduleId: String
    let kind: String
    let taggedAssets: Int64
    let entityCount: Int64
    let itemCount: Int64
}

struct ModuleScanSummary: Decodable {
    let moduleId: String
    let scanId: String
    let scanned: Int64
    let added: Int64
    let updated: Int64
    let missing: Int64
    let deleted: Int64
}

struct ModuleScanResult: Decodable {
    let moduleId: String
    let scan: ModuleScanSummary
    let rebuild: ModuleRebuildSummary
}

struct CurateMoveJobSnapshot: Decodable, Identifiable, Hashable {
    let id: String
    let projectPath: String
    let projectName: String
    let status: String // "running" | "completed" | "cancelled" | "aborted"
    let total: Int
    let processed: Int
    let successCount: Int
    let skippedCount: Int
    let failedCount: Int
    let currentItem: String?
    let abortReason: String?
    let errors: [String]
    let startedAt: Int64
    let finishedAt: Int64?

    var isRunning: Bool { status == "running" }
}

// MARK: - V2 创作者与文件夹层级浏览

struct CreatorStudioStat: Decodable, Identifiable, Hashable {
    let studio: String
    let creatorCount: Int64
    let assetCount: Int64
    let totalBytes: Int64

    var id: String { studio }
}

struct CreatorSummaryV2: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let aliases: [String]
    let avatarAssetId: String?
    let bannerAssetId: String?
    let coverAssetId: String?
    let bio: String?
    let socialLinks: [String: String]
    let studios: [String]
    let studioCounts: [String: Int64]
    let videoCount: Int64
    let imageCount: Int64
    let albumCount: Int64
    let mediaCount: Int64
    let totalBytes: Int64
    let latestUpdatedAt: Int64

    var primaryCoverId: String? {
        avatarAssetId ?? coverAssetId ?? bannerAssetId
    }
}

struct CreatorAssetV2: Decodable, Identifiable, Hashable {
    let id: String
    let rootId: String
    let rootKind: String
    let remotePath: String
    let fileName: String
    let parentPath: String
    let mediaType: String
    let sizeBytes: Int64
    let durationSeconds: Int64?
    let authorId: String?
    let authorName: String?
    let categoryName: String?
    let thumbnailAssetId: String?
    let albumName: String?

    var isVideo: Bool {
        if mediaType == "video" { return true }
        let ext = (fileName as NSString).pathExtension.lowercased()
        return ["mp4", "mkv", "mov", "avi", "wmv", "flv", "webm", "m4v", "ts"].contains(ext)
    }

    var isImage: Bool {
        if mediaType == "image" || mediaType == "comicPage" { return true }
        let ext = (fileName as NSString).pathExtension.lowercased()
        return ["jpg", "jpeg", "png", "webp", "gif", "heic", "bmp"].contains(ext)
    }

    var isComicArchive: Bool {
        if mediaType == "comicArchive" || mediaType == "pdf" { return true }
        let ext = (fileName as NSString).pathExtension.lowercased()
        return ["zip", "cbz", "rar", "cbr", "7z", "pdf"].contains(ext)
    }

    var effectiveThumbId: String {
        thumbnailAssetId ?? id
    }

    func toRemoteBrowserEntry() -> RemoteBrowserEntry {
        RemoteBrowserEntry(
            path: remotePath,
            name: fileName,
            isDirectory: false,
            sizeBytes: sizeBytes,
            modifiedAt: nil,
            etag: nil,
            assetId: id,
            mediaType: mediaType,
            thumbnailSource: nil,
            coverAssetId: thumbnailAssetId ?? id,
            durationSeconds: durationSeconds,
            progressSeconds: nil
        )
    }
}

struct FolderCardV2: Decodable, Identifiable, Hashable {
    let name: String
    let subPath: String
    let studioName: String
    let itemCount: Int64
    let videoCount: Int64
    let imageCount: Int64
    let totalBytes: Int64
    let coverAssetId: String?
    let previewAssetIds: [String]

    var id: String { "\(studioName)|\(subPath)" }

    /// 文件夹里仅包着 1 个视频（无其他文件）时，支持一键直播免进空壳目录。
    var isSingleVideoWrapper: Bool {
        itemCount == 1 && videoCount == 1 && imageCount == 0
    }

    var singleVideoAssetId: String? {
        guard isSingleVideoWrapper else { return nil }
        return previewAssetIds.first ?? coverAssetId
    }
}

struct FolderBrowsePage: Decodable {
    let subPath: String
    let breadcrumbs: [String]
    let folders: [FolderCardV2]
    let files: [CreatorAssetV2]
    let totalFolders: Int64
    let totalFiles: Int64
    let total: Int64
}

struct CreatorFolderResponse: Decodable {
    let creator: CreatorSummaryV2
    let page: FolderBrowsePage
}

// MARK: - V2 创作者建议合并

struct MergeCandidateAuthor: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let aliases: [String]
    let studios: [String]
    let paths: [String]
    let mediaCount: Int64
    let totalBytes: Int64
    let coverAssetId: String?
}

struct CreatorMergeSuggestion: Decodable, Identifiable, Hashable {
    let authorA: MergeCandidateAuthor
    let authorB: MergeCandidateAuthor
    let reason: String
    let score: Int64

    var id: String { "\(authorA.id)|\(authorB.id)" }
}

struct VerifyCreatorMergeResult: Decodable {
    let keepAuthorId: String
    let keepAuthorName: String
    let mergedAuthorId: String
    let mergedAuthorName: String
    let addedAliases: [String]
    let remainingOldAssets: Int64
    let keepTotalAssets: Int64
    let fullyMerged: Bool
}

// MARK: - V2 专题合集

struct CollectionChannelStat: Decodable, Identifiable, Hashable {
    let channel: String
    let albumCount: Int64
    let itemCount: Int64
    let videoCount: Int64
    let totalBytes: Int64

    var id: String { channel }
}

struct CollectionAlbumV2: Decodable, Identifiable, Hashable {
    let id: String
    let channel: String
    let name: String
    let remotePath: String
    let isDirect: Bool
    let coverAssetId: String?
    let previewAssetIds: [String]
    let itemCount: Int64
    let videoCount: Int64
    let imageCount: Int64
    let totalBytes: Int64
    let updatedAt: Int64

    /// 单视频外壳合集支持一键直播。
    var isSingleVideoWrapper: Bool {
        itemCount == 1 && videoCount == 1 && imageCount == 0
    }

    var singleVideoAssetId: String? {
        guard isSingleVideoWrapper else { return nil }
        return previewAssetIds.first ?? coverAssetId
    }
}

struct CollectionAlbumsPage: Decodable {
    let albums: [CollectionAlbumV2]
    let total: Int64
}

struct CollectionFolderResponse: Decodable {
    let album: CollectionAlbumV2
    let page: FolderBrowsePage
}

// MARK: - 创作者 / 合集智能作品

struct SmartWorkMediaItem: Codable, Identifiable {
    let assetId: String
    let name: String
    let displayTitle: String
    let remotePath: String
    let mediaType: String
    let sizeBytes: Int64
    let durationSec: Double?
    let thumbnailAssetId: String?
    let updatedAt: Int64

    var id: String { assetId }

    init(
        assetId: String,
        name: String,
        displayTitle: String,
        remotePath: String,
        mediaType: String,
        sizeBytes: Int64,
        durationSec: Double? = nil,
        thumbnailAssetId: String? = nil,
        updatedAt: Int64 = 0
    ) {
        self.assetId = assetId
        self.name = name
        self.displayTitle = displayTitle
        self.remotePath = remotePath
        self.mediaType = mediaType
        self.sizeBytes = sizeBytes
        self.durationSec = durationSec
        self.thumbnailAssetId = thumbnailAssetId
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        assetId = (try? c.decodeIfPresent(String.self, forKey: .assetId)) ?? ""
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        displayTitle = (try? c.decodeIfPresent(String.self, forKey: .displayTitle)) ?? name
        remotePath = (try? c.decodeIfPresent(String.self, forKey: .remotePath)) ?? ""
        mediaType = (try? c.decodeIfPresent(String.self, forKey: .mediaType)) ?? ""
        sizeBytes = (try? c.decodeIfPresent(Int64.self, forKey: .sizeBytes)) ?? 0
        durationSec = try? c.decodeIfPresent(Double.self, forKey: .durationSec)
        thumbnailAssetId = try? c.decodeIfPresent(String.self, forKey: .thumbnailAssetId)
        updatedAt = (try? c.decodeIfPresent(Int64.self, forKey: .updatedAt)) ?? 0
    }

    private enum CodingKeys: String, CodingKey {
        case assetId, name, displayTitle, remotePath, mediaType, sizeBytes, durationSec, thumbnailAssetId, updatedAt
    }
}

struct SmartWorkItem: Codable, Identifiable {
    let id: String
    let kind: String
    let title: String
    let groupName: String?
    let studioName: String?
    let folderPath: String
    let videoCount: Int
    let imageCount: Int
    let totalSizeBytes: Int64
    let latestUpdatedAt: Int64
    let coverAssetId: String?
    let previewAssetIds: [String]
    let primaryVideo: SmartWorkMediaItem?
    let videos: [SmartWorkMediaItem]
    let images: [SmartWorkMediaItem]

    init(
        id: String,
        kind: String,
        title: String,
        groupName: String? = nil,
        studioName: String? = nil,
        folderPath: String = "",
        videoCount: Int = 0,
        imageCount: Int = 0,
        totalSizeBytes: Int64 = 0,
        latestUpdatedAt: Int64 = 0,
        coverAssetId: String? = nil,
        previewAssetIds: [String] = [],
        primaryVideo: SmartWorkMediaItem? = nil,
        videos: [SmartWorkMediaItem] = [],
        images: [SmartWorkMediaItem] = []
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.groupName = groupName
        self.studioName = studioName
        self.folderPath = folderPath
        self.videoCount = videoCount
        self.imageCount = imageCount
        self.totalSizeBytes = totalSizeBytes
        self.latestUpdatedAt = latestUpdatedAt
        self.coverAssetId = coverAssetId
        self.previewAssetIds = previewAssetIds
        self.primaryVideo = primaryVideo
        self.videos = videos
        self.images = images
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? "album"
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        groupName = try? c.decodeIfPresent(String.self, forKey: .groupName)
        studioName = try? c.decodeIfPresent(String.self, forKey: .studioName)
        folderPath = (try? c.decodeIfPresent(String.self, forKey: .folderPath)) ?? ""
        videoCount = (try? c.decodeIfPresent(Int.self, forKey: .videoCount)) ?? 0
        imageCount = (try? c.decodeIfPresent(Int.self, forKey: .imageCount)) ?? 0
        totalSizeBytes = (try? c.decodeIfPresent(Int64.self, forKey: .totalSizeBytes)) ?? 0
        latestUpdatedAt = (try? c.decodeIfPresent(Int64.self, forKey: .latestUpdatedAt)) ?? 0
        coverAssetId = try? c.decodeIfPresent(String.self, forKey: .coverAssetId)
        previewAssetIds = (try? c.decodeIfPresent([String].self, forKey: .previewAssetIds)) ?? []
        primaryVideo = try? c.decodeIfPresent(SmartWorkMediaItem.self, forKey: .primaryVideo)
        videos = (try? c.decodeIfPresent([SmartWorkMediaItem].self, forKey: .videos)) ?? []
        images = (try? c.decodeIfPresent([SmartWorkMediaItem].self, forKey: .images)) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, groupName, studioName, folderPath, videoCount, imageCount
        case totalSizeBytes, latestUpdatedAt, coverAssetId, previewAssetIds, primaryVideo, videos, images
    }
}

struct SmartWorkGroupCount: Codable, Identifiable {
    let name: String
    let count: Int

    var id: String { name }

    init(name: String, count: Int = 0) {
        self.name = name
        self.count = count
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        count = (try? c.decodeIfPresent(Int.self, forKey: .count)) ?? 0
    }

    private enum CodingKeys: String, CodingKey { case name, count }
}

struct SmartWorksStats: Codable {
    let totalWorks: Int
    let singleVideoCount: Int
    let albumCount: Int
    let totalVideoCount: Int
    let totalImageCount: Int
    let archiveCount: Int

    init(
        totalWorks: Int = 0,
        singleVideoCount: Int = 0,
        albumCount: Int = 0,
        totalVideoCount: Int = 0,
        totalImageCount: Int = 0,
        archiveCount: Int = 0
    ) {
        self.totalWorks = totalWorks
        self.singleVideoCount = singleVideoCount
        self.albumCount = albumCount
        self.totalVideoCount = totalVideoCount
        self.totalImageCount = totalImageCount
        self.archiveCount = archiveCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        totalWorks = (try? c.decodeIfPresent(Int.self, forKey: .totalWorks)) ?? 0
        singleVideoCount = (try? c.decodeIfPresent(Int.self, forKey: .singleVideoCount)) ?? 0
        albumCount = (try? c.decodeIfPresent(Int.self, forKey: .albumCount)) ?? 0
        totalVideoCount = (try? c.decodeIfPresent(Int.self, forKey: .totalVideoCount)) ?? 0
        totalImageCount = (try? c.decodeIfPresent(Int.self, forKey: .totalImageCount)) ?? 0
        archiveCount = (try? c.decodeIfPresent(Int.self, forKey: .archiveCount)) ?? 0
    }

    private enum CodingKeys: String, CodingKey {
        case totalWorks, singleVideoCount, albumCount, totalVideoCount, totalImageCount, archiveCount
    }
}

struct SmartWorksPage: Codable {
    let items: [SmartWorkItem]
    let total: Int
    let hasMore: Bool
    let groups: [SmartWorkGroupCount]
    let archives: [SmartWorkMediaItem]
    let allVideos: [SmartWorkMediaItem]
    let stats: SmartWorksStats

    init(
        items: [SmartWorkItem] = [],
        total: Int = 0,
        hasMore: Bool = false,
        groups: [SmartWorkGroupCount] = [],
        archives: [SmartWorkMediaItem] = [],
        allVideos: [SmartWorkMediaItem] = [],
        stats: SmartWorksStats = SmartWorksStats()
    ) {
        self.items = items
        self.total = total
        self.hasMore = hasMore
        self.groups = groups
        self.archives = archives
        self.allVideos = allVideos
        self.stats = stats
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = (try? c.decodeIfPresent([SmartWorkItem].self, forKey: .items)) ?? []
        total = (try? c.decodeIfPresent(Int.self, forKey: .total)) ?? items.count
        hasMore = (try? c.decodeIfPresent(Bool.self, forKey: .hasMore)) ?? false
        groups = (try? c.decodeIfPresent([SmartWorkGroupCount].self, forKey: .groups)) ?? []
        archives = (try? c.decodeIfPresent([SmartWorkMediaItem].self, forKey: .archives)) ?? []
        allVideos = (try? c.decodeIfPresent([SmartWorkMediaItem].self, forKey: .allVideos)) ?? []
        stats = (try? c.decodeIfPresent(SmartWorksStats.self, forKey: .stats)) ?? SmartWorksStats()
    }

    private enum CodingKeys: String, CodingKey { case items, total, hasMore, groups, archives, allVideos, stats }
}

// MARK: - V2 写真图集

struct GalleryModelStat: Decodable, Identifiable, Hashable {
    let modelName: String
    let setCount: Int64
    let itemCount: Int64
    let totalBytes: Int64
    let coverAssetId: String?
    let coverIsArchive: Bool?
    let coverPageIndex: Int?

    var id: String { modelName }
}

struct GallerySetV2: Decodable, Identifiable, Hashable {
    let id: String
    let modelName: String
    let albumName: String
    let remotePath: String
    let isArchive: Bool
    let coverAssetId: String?
    let coverPageIndex: Int?
    let itemCount: Int64
    let totalBytes: Int64
    let updatedAt: Int64
}

struct GallerySetsPage: Decodable {
    let sets: [GallerySetV2]
    let total: Int64
}

// MARK: - 通用格式化工具

enum PMLFormatters {
    static func bytes(_ value: Int64) -> String {
        guard value > 0 else { return "0 B" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var v = Double(value)
        var idx = 0
        while v >= 1024 && idx < units.count - 1 {
            v /= 1024
            idx += 1
        }
        return v >= 100 ? String(format: "%.0f %@", v, units[idx]) : String(format: "%.1f %@", v, units[idx])
    }

    static func duration(_ seconds: Int64?) -> String? {
        guard let seconds, seconds > 0 else { return nil }
        let h = seconds / 3600
        let m = (seconds % 3600) / 60
        let s = seconds % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}


// MARK: - 漫画库 V1（脱离目录自动识别作者与系列）

struct ComicWorkItem: Decodable, Identifiable, Hashable {
    let id: String
    let title: String
    let translatedTitle: String?
    let authors: [String]
    let circle: String?
    let parody: String?
    let eventTag: String?
    let translators: [String]
    let tags: [String]
    let language: String
    let isUncensored: Bool
    let isFullColor: Bool
    let isDl: Bool
    let isOngoing: Bool
    let coverAssetId: String?
    let coverIsArchive: Bool
    let coverPageIndex: Int?
    let volumeCount: Int64
    let totalPages: Int64?
    let totalBytes: Int64
    let source: String
    let category: String?
    let publishedAt: String?
    let rating: Double?
    var userRating: Double?
    let summary: String?
    let updatedAt: Int64
    let lastReadVolumeId: String?
    let lastReadVolumeLabel: String?
    let readPage: Int64?
    let readTotalPages: Int64?
    let readPercent: Int64?
    let readStatus: String?
    let lastReadAt: Int64?

    var displayTitle: String {
        let translated = translatedTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return translated.isEmpty ? title : translated
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, translatedTitle, authors, circle, parody, eventTag, translators, tags, language
        case isUncensored, isFullColor, isDl, isOngoing, coverAssetId, coverIsArchive, coverPageIndex
        case volumeCount, totalPages, totalBytes, source, category, publishedAt, rating, userRating, summary, updatedAt
        case lastReadVolumeId, lastReadVolumeLabel, readPage, readTotalPages, readPercent, readStatus, lastReadAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        translatedTitle = try? c.decodeIfPresent(String.self, forKey: .translatedTitle)
        authors = (try? c.decodeIfPresent([String].self, forKey: .authors)) ?? []
        circle = try? c.decodeIfPresent(String.self, forKey: .circle)
        parody = try? c.decodeIfPresent(String.self, forKey: .parody)
        eventTag = try? c.decodeIfPresent(String.self, forKey: .eventTag)
        translators = (try? c.decodeIfPresent([String].self, forKey: .translators)) ?? []
        tags = (try? c.decodeIfPresent([String].self, forKey: .tags)) ?? []
        language = (try? c.decodeIfPresent(String.self, forKey: .language)) ?? ""
        isUncensored = (try? c.decodeIfPresent(Bool.self, forKey: .isUncensored)) ?? false
        isFullColor = (try? c.decodeIfPresent(Bool.self, forKey: .isFullColor)) ?? false
        isDl = (try? c.decodeIfPresent(Bool.self, forKey: .isDl)) ?? false
        isOngoing = (try? c.decodeIfPresent(Bool.self, forKey: .isOngoing)) ?? false
        coverAssetId = try? c.decodeIfPresent(String.self, forKey: .coverAssetId)
        coverIsArchive = (try? c.decodeIfPresent(Bool.self, forKey: .coverIsArchive)) ?? false
        coverPageIndex = try? c.decodeIfPresent(Int.self, forKey: .coverPageIndex)
        volumeCount = (try? c.decodeIfPresent(Int64.self, forKey: .volumeCount)) ?? 0
        totalPages = try? c.decodeIfPresent(Int64.self, forKey: .totalPages)
        totalBytes = (try? c.decodeIfPresent(Int64.self, forKey: .totalBytes)) ?? 0
        source = (try? c.decodeIfPresent(String.self, forKey: .source)) ?? ""
        category = try? c.decodeIfPresent(String.self, forKey: .category)
        publishedAt = try? c.decodeIfPresent(String.self, forKey: .publishedAt)
        rating = try? c.decodeIfPresent(Double.self, forKey: .rating)
        userRating = try? c.decodeIfPresent(Double.self, forKey: .userRating)
        summary = try? c.decodeIfPresent(String.self, forKey: .summary)
        updatedAt = (try? c.decodeIfPresent(Int64.self, forKey: .updatedAt)) ?? 0
        lastReadVolumeId = try? c.decodeIfPresent(String.self, forKey: .lastReadVolumeId)
        lastReadVolumeLabel = try? c.decodeIfPresent(String.self, forKey: .lastReadVolumeLabel)
        readPage = try? c.decodeIfPresent(Int64.self, forKey: .readPage)
        readTotalPages = try? c.decodeIfPresent(Int64.self, forKey: .readTotalPages)
        readPercent = try? c.decodeIfPresent(Int64.self, forKey: .readPercent)
        readStatus = try? c.decodeIfPresent(String.self, forKey: .readStatus)
        lastReadAt = try? c.decodeIfPresent(Int64.self, forKey: .lastReadAt)
    }
}

struct ComicTranslateResult: Codable {
    let workId: String
    let originalTitle: String
    let translatedTitle: String?
    let engine: String
}

struct ComicBatchTranslateItem: Codable, Identifiable {
    let workId: String
    let originalTitle: String
    let translatedTitle: String?

    var id: String { workId }
}

struct ComicBatchTranslateResult: Codable {
    let items: [ComicBatchTranslateItem]
    let translatedCount: Int
    let engine: String
}

struct ComicVolumeItem: Decodable, Identifiable, Hashable {
    let id: String
    let workId: String
    let volumeLabel: String
    let sortIndex: Double
    let isArchive: Bool
    let assetId: String
    let folderPath: String?
    let fileName: String
    let remotePath: String
    let pageCount: Int64
    let sizeBytes: Int64
    let readPage: Int64?
    let completed: Bool?
}

struct ComicWorkDetail: Decodable {
    var work: ComicWorkItem
    let volumes: [ComicVolumeItem]
    let relatedByAuthor: [ComicWorkItem]
    let relatedByParody: [ComicWorkItem]
}

struct ComicLibraryPage: Decodable {
    let items: [ComicWorkItem]
    let total: Int64
    let hasMore: Bool
}

struct ComicAuthorItem: Decodable, Identifiable, Hashable {
    var id: String { name }
    let name: String
    let circle: String?
    let workCount: Int64
    let volumeCount: Int64
    let coverAssetId: String?
    let coverIsArchive: Bool
}

struct ComicFilterFacet: Decodable, Identifiable, Hashable {
    var id: String { name }
    let name: String
    let count: Int64
}

struct ComicFilterOptions: Decodable {
    let categories: [ComicFilterFacet]?
    let genres: [ComicFilterFacet]?
    let years: [ComicFilterFacet]?
    let authors: [ComicFilterFacet]
    let parodies: [ComicFilterFacet]
    let tags: [ComicFilterFacet]
}

struct ComicLibraryStats: Decodable {
    let totalWorks: Int64
    let totalVolumes: Int64
    let totalSeries: Int64
    let totalAuthors: Int64
    let zhCount: Int64
    let rawCount: Int64
    let uncensoredCount: Int64
    let archiveVolumes: Int64
    let folderVolumes: Int64
    let enrichedCount: Int64?
}

struct ComicExternalCandidate: Codable, Identifiable {
    var id: String { "\(source):\(externalId)" }
    let source: String
    let externalId: String
    let externalUrl: String?
    let title: String
    let authors: [String]
    let circle: String?
    let parody: String?
    let tags: [String]
    let rating: Double?
    let publishedAt: String?
    let summary: String?
    let coverUrl: String?
    let matchReason: String
}

struct ComicBatchResultItem: Decodable, Identifiable {
    var id: String { "\(workId)-\(ok)" }
    let workId: String
    let title: String
    let ok: Bool
    let source: String?
    let tagsAdded: Int
    let error: String?
}

struct ComicBatchProgress: Decodable {
    let running: Bool
    let total: Int
    let completed: Int
    let succeeded: Int
    let failed: Int
    let currentTitle: String?
    let lastError: String?
    let recentItems: [ComicBatchResultItem]?
}

struct OnlineComicConfigView: Decodable {
    let jmDomains: [String]
    let jmImageDomains: [String]
    let picaEmail: String
    let picaHasPassword: Bool
    let picaLoggedIn: Bool
    let picaChannel: String
    let comicSaveDir: String?
    let gallerySaveDir: String?
    let autoSyncAfterDownload: Bool?

    var effectiveComicSaveDir: String {
        let trimmed = comicSaveDir?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "/115open/漫画" : trimmed
    }

    var effectiveGallerySaveDir: String {
        let trimmed = gallerySaveDir?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "/115open/图集" : trimmed
    }

    var effectiveAutoSyncAfterDownload: Bool {
        autoSyncAfterDownload ?? true
    }
}

struct OnlineComicItem: Decodable, Identifiable, Hashable {
    var id: String { "\(source):\(comicId)" }
    let source: String
    let comicId: String
    let title: String
    let author: String
    let coverUrl: String
    let category: String
    let tags: [String]

    private enum CodingKeys: String, CodingKey {
        case source
        case comicId = "id"
        case title, author, coverUrl, category, tags
    }
}

struct OnlineComicPageResult: Decodable {
    let source: String
    let items: [OnlineComicItem]
    let page: Int
    let hasMore: Bool
    let total: Int64?
}

struct OnlineComicChapter: Decodable, Identifiable, Hashable {
    let id: String
    let order: Int
    let title: String
}

struct OnlineComicDetail: Decodable {
    let source: String
    let id: String
    let title: String
    let authors: [String]
    let coverUrl: String
    let description: String
    let tags: [String]
    let isFavourite: Bool?
    let chapters: [OnlineComicChapter]
    let isDownloaded: Bool?
    let downloadedChapterIds: [String]?
    let activeDownloadChapterIds: [String]?
    let downloadedSaveKinds: [String]?
}

struct OnlineChapterPagesResult: Decodable {
    let source: String
    let comicId: String
    let chapterId: String
    let images: [String]
}

struct ComicMagnetItem: Decodable, Identifiable, Hashable {
    var id: String { infoHash }
    let title: String
    let magnet: String
    let infoHash: String
    let size: String
    let seeders: Int
    let leechers: Int
    let pubDate: String
    let source: String
}

struct CbzPackageTask: Decodable, Identifiable {
    var id: String { taskId }
    let taskId: String
    let status: String
    let stage: String?
    let title: String
    let total: Int
    let completed: Int
    let fileName: String?
    let downloadUrl: String?
    let targetDir: String?
    let cloudPath: String?
    let sizeBytes: UInt64?
    let error: String?
    let source: String?
    let comicId: String?
    let chapterId: String?
    let chapterName: String?
    let author: String?
    let coverUrl: String?
    let saveKind: String?
    let createdAt: Int64?
    let updatedAt: Int64?
}

struct DownloadedOnlineComicsSummary: Decodable {
    let comicKeys: [String]
    let chapterKeys: [String]
    let activeComicKeys: [String]
    let activeChapterKeys: [String]
}

struct CbzDefaultDirResponse: Decodable {
    let defaultDir: String
    let comicSaveDir: String?
    let gallerySaveDir: String?
}

struct InboxCleanRule: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let ruleType: String
    let pattern: String
    let replacement: String
    let isRegex: Bool
    let maxSizeMb: UInt64?
    let enabled: Bool
    let note: String?
    let createdAt: Int64
}

struct FsEntryResult: Decodable {
    let ok: Bool
    let path: String?
    let name: String?
    let message: String?
}

struct FsBatchResult: Decodable {
    let ok: Bool
    let succeeded: Int?
    let failed: Int?
    let targetDir: String?
    let trashed: Bool?
    let errors: [String]?
    let message: String?
}

struct UniversalMagnetItem: Decodable, Identifiable, Hashable {
    var id: String { infoHash }
    let title: String
    let magnet: String
    let infoHash: String
    let sizeBytes: UInt64
    let sizeText: String
    let seeders: Int
    let leechers: Int
    let category: String
    let source: String
    let tracker: String
    let pubDate: String
    let timestamp: Int64
    let cnSub: Bool?
    let hd: Bool?
}

struct MagnetSourceStat: Decodable, Identifiable, Hashable {
    var id: String { source }
    let source: String
    let label: String
    let count: Int
    let ok: Bool
    let elapsedMs: UInt64
    let error: String?
}

struct MagnetSearchResponse: Decodable {
    let query: String
    let total: Int
    let items: [UniversalMagnetItem]
    let sourceStats: [MagnetSourceStat]
}

struct MagnetFileEntry: Decodable, Identifiable, Hashable {
    var id: String { "\(path)-\(sizeBytes)" }
    let path: String
    let sizeBytes: UInt64
    let sizeText: String
}

struct MagnetFilesResponse: Decodable {
    let infoHash: String
    let name: String
    let totalSizeBytes: UInt64
    let totalSizeText: String
    let fileCount: Int
    let files: [MagnetFileEntry]
    let source: String
}

struct OfflineDownloadConfig: Decodable {
    let inboxPath: String
    let trashPath: String
    let movieDir: String
    let comicDir: String
    let galleryDir: String
    let creatorDir: String
    let collectionDir: String
}

struct OfflineDownloadTask: Decodable, Identifiable, Hashable {
    let id: String
    let infoHash: String
    let title: String
    let magnet: String
    let targetDir: String
    let category: String
    let status: String
    let message: String?
    let createdAt: Int64
}

struct OfflineQuotaInfo: Decodable {
    let total: Int64
    let used: Int64
    let left: Int64
}

struct CloudOfflineFile: Decodable, Identifiable, Hashable {
    var id: String { "\(infoHash)-\(fileId)-\(addTime)" }
    let name: String
    let sizeBytes: UInt64
    let sizeText: String
    let url: String
    let status: Int
    let statusCategory: String
    let infoHash: String
    let fileId: String
    let addTime: Int64
    let percentDone: Double
}

struct OfflineCloudStatusResponse: Decodable {
    let cloudName: String
    let quota: OfflineQuotaInfo
    let page: Int
    let pageSize: Int
    let pageCount: Int
    let totalCount: Int64
    let items: [CloudOfflineFile]
}

struct BatchOfflineSubmitItemResult: Decodable, Identifiable {
    var id: String { "\(input)-\(ok)" }
    let input: String
    let ok: Bool
    let message: String
}

struct BatchOfflineSubmitResponse: Decodable {
    let total: Int
    let succeeded: Int
    let failed: Int
    let targetDir: String
    let results: [BatchOfflineSubmitItemResult]
}

struct OfflinedSignaturesResponse: Decodable {
    let hashes: [String]
    let urls: [String]
    let cloudSyncedAt: Int64?
}

struct InboxFileEntry: Decodable, Identifiable, Hashable {
    var id: String { fullPath }
    let name: String
    let fullPath: String
    let sizeBytes: UInt64
    let sizeText: String
    let reason: String
}

struct InboxFileRename: Codable, Identifiable, Hashable {
    var id: String { fullPath }
    let fullPath: String
    let oldName: String
    let newName: String
}

struct InboxPlanItem: Decodable, Identifiable, Hashable {
    var id: String { fullPath }
    var name: String
    var fullPath: String
    let isDir: Bool
    let totalSizeBytes: UInt64
    let totalSizeText: String
    let suggestedName: String
    let suggestedCategory: String
    let presetCategory: String?
    var needsClean: Bool
    let flattenSourceDir: String?
    let flattenWrapperDir: String?
    let flattenLevels: Int?
    let keptFiles: [InboxFileEntry]
    var junkFiles: [InboxFileEntry]
    var fileRenames: [InboxFileRename]?
    let subDirs: [InboxFileEntry]?
}

struct InboxScanProgress: Decodable, Hashable {
    let running: Bool
    let scannedItems: Int
    let totalItems: Int
    let currentName: String
    let startedAt: Int64?
    let finishedAt: Int64?
    let lastError: String?
}

struct InboxCleanJob: Decodable, Identifiable, Hashable {
    let id: String
    let batchId: String
    let itemPath: String
    let itemName: String
    let status: String
    let stage: String
    let progressDone: Int
    let progressTotal: Int
    let movedTrashCount: Int
    let renamedFilesCount: Int
    let newPath: String
    let message: String
    let error: String
    let createdAt: Int64
    let updatedAt: Int64
}

struct InboxOrganizeState: Decodable {
    let inboxPath: String
    let trashPath: String
    let config: OfflineDownloadConfig
    let hasSnapshot: Bool
    let scannedAt: Int64?
    let updatedAt: Int64?
    let items: [InboxPlanItem]
    let scan: InboxScanProgress
    let cleanJobs: [InboxCleanJob]
    let activeCleanCount: Int
}

struct InboxScanResponse: Decodable {
    let inboxPath: String
    let trashPath: String
    let config: OfflineDownloadConfig
    let items: [InboxPlanItem]
}

struct CleanInboxItemResponse: Decodable {
    let ok: Bool
    let movedTrashCount: Int
    let newPath: String
    let message: String
}

struct ArchiveInboxItemResponse: Decodable {
    let ok: Bool
    let destDir: String
    let message: String
}

struct InboxTrashItem: Decodable, Identifiable, Hashable {
    var id: String { fullPath }
    let name: String
    let fullPath: String
    let isDir: Bool
    let sizeBytes: UInt64
    let sizeText: String
}

struct InboxTrashGroup: Decodable, Identifiable, Hashable {
    var id: String { groupPath }
    let groupName: String
    let groupPath: String
    let suggestedRestoreDir: String
    let restoreDirExists: Bool
    let items: [InboxTrashItem]
}

struct InboxTrashResponse: Decodable {
    let trashPath: String
    let inboxPath: String
    let groups: [InboxTrashGroup]
    let looseItems: [InboxTrashItem]
}

struct RestoreInboxTrashResponse: Decodable {
    let ok: Bool
    let restoredCount: Int
    let targetDir: String
    let message: String
}

struct Cd2FolderEntry: Decodable, Identifiable, Hashable {
    var id: String { fullPath }
    let name: String
    let fullPath: String
}

struct Cd2FoldersResponse: Decodable {
    let currentPath: String
    let parentPath: String?
    let folders: [Cd2FolderEntry]
}
