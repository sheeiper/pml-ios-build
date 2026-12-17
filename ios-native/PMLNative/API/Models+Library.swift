import Foundation

// MARK: - M4 首页 / 创作者

struct LibraryOverview: Decodable {
    let roots: Int64
    let assets: Int64
    let images: Int64
    let videos: Int64
    let shortVideos: Int64
    let comics: Int64
    let authors: Int64
    let collections: Int64
    let totalBytes: Int64
    let directories: Int64
    let unplayed: Int64
    let missingThumbnails: Int64
    let lastScanTime: Int64?
    let duplicateGroups: Int64
    let gallerySets: Int64
    let movies: Int64
}

struct LibraryAuthor: Decodable, Identifiable {
    let id: String
    let name: String
    let aliases: [String]
    let mediaCount: Int64
    let collectionCount: Int64
    let avatarAssetId: String?
    let coverAssetId: String?
    let bannerAssetId: String?
}

struct PlaybackHistoryItem: Decodable, Identifiable {
    let asset: LibraryAsset
    let positionSeconds: Double
    let updatedAt: Int64

    var id: String { asset.id }
}

struct MoviePlaybackHistoryItem: Decodable, Identifiable {
    let number: String
    let title: String
    let translatedTitle: String?
    let coverUrl: String?
    let assetId: String
    let fileName: String
    let remotePath: String
    let positionSeconds: Double
    let durationSeconds: Int64?
    let updatedAt: Int64

    var id: String { "\(number)-\(assetId)" }

    var displayTitle: String {
        let translated = translatedTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return translated.isEmpty ? title : translated
    }
}

struct GalleryHistoryItem: Decodable, Identifiable {
    let setId: String
    let title: String
    let coverAssetId: String?
    let pageIndex: Int64
    let totalPages: Int64
    let updatedAt: Int64

    var id: String { setId }
}

// MARK: - M5 扫描 / 设置

struct ScanResult: Decodable {
    let rootsScanned: Int
    let filesIndexed: Int
    let message: String
}

struct ScanProgress: Decodable {
    let running: Bool
    let phase: String
    let percent: Double
    let message: String
    let filesFound: Int
    let rootsTotal: Int
    let rootsCompleted: Int
    let currentRoot: String?
    let currentDirectory: String?
    let skippedDirectories: Int
    let failedDirectories: [String]
    let indexingTotal: Int
    let indexingCompleted: Int
    let analysisTotal: Int
    let analysisCompleted: Int
    let directoriesScanned: Int
    let error: String?
}

struct CacheStats: Decodable {
    let thumbnailBytes: UInt64
    let comicBytes: UInt64
    let databaseBytes: UInt64
    let shortVideoHistoryCount: Int64
    let shortVideoCacheBytes: UInt64
    let shortVideoCacheMaxBytes: UInt64
    let totalIndexedFiles: Int64
    let totalIndexedDirectories: Int64
    let lastScanTime: Int64?
    let lastScanDurationSecs: UInt64?
}

struct AutomationSettings: Codable, Equatable {
    var scheduledScanEnabled: Bool
    var scheduledScanTime: String
    var scheduledScanAvoidActive: Bool
    var lastScanTime: Int64?
    var lastScanDurationSecs: UInt64?
    var shortVideoCacheMaxBytes: UInt64
}

struct AlistAccelConfig: Codable, Equatable {
    var enabled: Bool
    var apiUrl: String
    var username: String
    var password: String?
    var cd2Prefix: String
    var alistPrefix: String
}

struct AlistTestResult: Decodable {
    let ok: Bool
    let message: String
}

struct MediaStreamInfo: Decodable {
    let accelerated: Bool
    let provider: String
    let accelProvider: String?
}

struct FolderDuplicateFileItem: Decodable, Identifiable {
    var id: String { assetId }
    let assetId: String
    let fileName: String
    let remotePath: String
    let mediaType: String
    let sizeBytes: Int64
    let matchReason: String
}

struct FolderDuplicateSummary: Decodable {
    let folderPath: String
    let displayName: String
    let moduleId: String
    let fileCount: Int
    let totalBytes: Int64
    let isRecommendedKeep: Bool
}

struct FolderDuplicatePair: Decodable, Identifiable {
    var id: String { pairKey }
    let pairKey: String
    let relation: String
    let relationLabel: String
    let coveragePct: Double
    let sizeCoveragePct: Double
    let jaccardPct: Double
    let overlapFiles: Int
    let overlapBytes: Int64
    let reclaimableBytes: Int64
    let ignored: Bool
    let folderA: FolderDuplicateSummary
    let folderB: FolderDuplicateSummary
    let sharedFiles: [FolderDuplicateFileItem]
    let onlyInA: [FolderDuplicateFileItem]
    let onlyInB: [FolderDuplicateFileItem]
}

struct AdSuspectItem: Decodable, Identifiable {
    var id: String { assetId }
    let assetId: String
    let fileName: String
    let remotePath: String
    let parentPath: String
    let mediaType: String
    let sizeBytes: Int64
    let moduleId: String
    let reason: String
}

struct FolderDuplicateReport: Decodable {
    let analyzedFolders: Int
    let analyzedAssets: Int
    let totalPairs: Int
    let ignoredPairsCount: Int
    let totalReclaimableBytes: Int64
    let pairs: [FolderDuplicatePair]
    let adSuspectsTotal: Int
    let adSuspectsBytes: Int64
    let adSuspects: [AdSuspectItem]
}
