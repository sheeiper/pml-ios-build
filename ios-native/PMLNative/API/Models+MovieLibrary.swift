import Foundation

/// Server-side paged movie-library query. The server owns filtering, facets and ordering.
public struct MovieLibraryPage: Codable {
    public let items: [MovieMetadata]
    public let total: Int
    public let makers: [String]
    public let actors: [String]
}

public struct ScrapeIssue: Codable, Identifiable, Hashable {
    public var id: String { "\(number)-\(updatedAt)" }
    public let number: String
    public let error: String
    public let category: String
    public let retryable: Bool
    public let updatedAt: Int64
    public let files: [UnrecognizedVideo]?
}

public struct ScrapeIssueCount: Codable, Identifiable, Hashable {
    public var id: String { category }
    public let category: String
    public let count: Int
}

public struct ScrapeIssuePage: Codable {
    public let items: [ScrapeIssue]
    public let total: Int
    public let counts: [ScrapeIssueCount]
}

public struct UnrecognizedVideo: Codable, Identifiable, Hashable {
    public let id: String
    public let fileName: String
    public let remotePath: String
}

public struct UnrecognizedVideoPage: Codable {
    public let items: [UnrecognizedVideo]
    public let total: Int
}

public struct MovieAssetPart: Codable, Identifiable, Hashable {
    public var id: String { assetId }
    public let assetId: String
    public let fileName: String
    public let remotePath: String
    public let sizeBytes: Int64
    public let durationSeconds: Double?
    public let partKind: String?
    public let partLabel: String?
    public let badges: [String]?
    public let priority: Int?
}

public struct RelatedMoviesGrouped: Codable {
    public let actorNames: [String]
    public let byActors: [MovieMetadata]
    public let makerName: String?
    public let byMaker: [MovieMetadata]
    public let actorBirthDates: [String: String]?
}

public struct MoviePerformer: Codable, Identifiable, Hashable {
    public let id: String
    public let name: String
    public let aliases: [String]
    public let avatarUrl: String?
    public let profileUrl: String?
    public let source: String
    public let status: String
    public let updatedAt: Int64
    public let movieCount: Int
    public let birthDate: String?
    public let heightCm: Int?
    public let measurements: String?
    public let hometown: String?
    public let hobby: String?
    public let bio: String?
    public let bloodType: String?
    public let debutYear: String?
    public let agency: String?
    public let latestReleaseDate: String?
    public let latestAddedAt: Int64?
    public let twitterUrl: String?
    public let instagramUrl: String?
}

public struct PerformerRecentRelease: Codable, Identifiable, Hashable {
    public var id: String { number }
    public let number: String
    public let title: String
    public let releaseDate: String?
    public let coverUrl: String?
    public let detailUrl: String
    public let inLibrary: Bool
    public let source: String
}

public struct PerformerRecentReleasesResult: Codable {
    public let performerId: String
    public let performerName: String
    public let sourceUrl: String?
    public let totalFetched: Int
    public let unownedCount: Int
    public let items: [PerformerRecentRelease]
}

public struct MovieMagnetItem: Codable, Identifiable, Hashable {
    public var id: String { magnet }
    public let title: String
    public let magnet: String
    public let size: String?
    public let date: String?
    public let tags: [String]
    public let seeders: Int?
    public let source: String
}

public struct MoviePerformerList: Codable {
    public let items: [MoviePerformer]
    public let total: Int
}

public struct MoviePerformerDetail: Codable {
    public let person: MoviePerformer
    public let movies: [MovieMetadata]
    public let total: Int
}

public struct MovieProfileCandidate: Codable {
    public let avatarUrl: String
    public let profileUrl: String
    public let name: String
}

public struct PerformerEnrichStats: Codable {
    public let totalPerformers: Int
    public let withAvatar: Int
    public let withProfileInfo: Int
    public let missingCount: Int
}

public struct PerformerEnrichProgress: Codable {
    public let running: Bool
    public let paused: Bool
    public let total: Int
    public let completed: Int
    public let enriched: Int
    public let failed: Int
    public let currentName: String?
    public let lastMessage: String?
}

public struct RemoteSyncReport: Codable {
    public let scannedDirs: Int
    public let addedFiles: Int
    public let updatedFiles: Int
    public let removedFiles: Int
    public let unboundMissingAssets: Int
    public let reboundExistingMovies: Int
    public let cleanedStaleFailures: Int
    public let pendingNewCount: Int
    public let pendingNewNumbers: [String]
}

public struct SubtitleSearchCandidate: Codable, Identifiable, Hashable {
    public var id: String { downloadUrl }
    public let title: String
    public let lang: String
    public let langLabel: String
    public let downloadUrl: String
    public let source: String
    public let durationMs: UInt64?
    public let durationDiffSec: Int64?
    public let durationMatched: Bool?
}

public struct TrailerQualityItem: Codable, Identifiable, Hashable {
    public var id: String { "\(label)-\(url)" }
    public let label: String
    public let url: String
}

public struct MovieTrailerResult: Codable, Hashable {
    public let number: String
    public let cid: String
    public let cached: Bool
    public let items: [TrailerQualityItem]
    public let fallbackUrl: String
}

public struct OnlineStreamSource: Codable, Identifiable, Hashable {
    public var id: String { url }
    public let name: String
    public let url: String
}

public struct OnlineStreamResult: Codable, Hashable {
    public let code: String
    public let via: String
    public let pageUrl: String
    public let searchUrl: String
    public let poster: String?
    public let title: String?
    public let proxied: Bool
    public let cached: Bool
    public let sources: [OnlineStreamSource]
}

public struct MovieCommentItem: Codable, Identifiable, Hashable {
    public var id: String { "\(author)-\(date ?? "")-\(text)" }
    public let author: String
    public let score: String?
    public let date: String?
    public let text: String
}

public struct EntityRatingResult: Codable {
    public let entityType: String
    public let entityId: String
    public let rating: Double?
}

public struct MovieCommentsResult: Codable, Hashable {
    public let number: String
    public let videoUrl: String
    public let total: Int
    public let items: [MovieCommentItem]
    public let notFound: Bool
    public let geoBlocked: Bool
    public let cached: Bool
    public let error: String?
    public let siteRating: Double?
    public let siteRatingCount: Int?
}

public struct MovieTranslateConfig: Codable, Hashable {
    public var endpoint: String
    public var apiKey: String
    public var model: String
}

public struct MovieTranslateTestResult: Codable, Hashable {
    public let ok: Bool
    public let activeEngine: String
    public let sampleInput: String
    public let sampleOutput: String
    public let latencyMs: Int
    public let llmConfigured: Bool
    public let llmOk: Bool
    public let llmMessage: String
    public let googleOk: Bool
    public let mymemoryOk: Bool
    public let error: String?
}

public struct MovieTitleTranslationResponse: Codable {
    public let number: String
    public let translatedTitle: String
    public let engine: String
    public let movie: MovieMetadata?
}

public struct MovieTitleBatchTranslatedItem: Codable, Hashable {
    public let number: String
    public let translatedTitle: String
}

public struct MovieTitleBatchTranslationResponse: Codable {
    public let items: [MovieTitleBatchTranslatedItem]
    public let engine: String
}

public struct SavedMovieSubtitle: Codable, Identifiable, Hashable {
    public let id: String
    public let number: String
    public let name: String
    public let lang: String
    public let source: String
    public let createdAt: Int64
}
