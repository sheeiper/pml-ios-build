import Foundation

// MARK: - 媒体源配置

struct ProviderConfig: Codable, Equatable {
    var providerType: String
    var cd2Endpoint: String? = nil
    var cd2User: String? = nil
    var cd2Password: String? = nil
    var alistEndpoint: String? = nil
    var alistToken: String? = nil
}

struct LibraryStatus: Decodable {
    let configured: Bool
    let connected: Bool
    let endpoint: String?
    let username: String?
    let hasSavedPassword: Bool
    let hasSavedToken: Bool
    let authMode: String
    let message: String
}

// MARK: - 资料库

struct LibraryRoot: Hashable {
    let id: String
    let kind: String
    let remotePath: String
}

extension LibraryModuleInfo {
    var directories: [LibraryRoot] {
        allPaths.map { LibraryRoot(id: id, kind: kind, remotePath: $0) }
    }
}

struct RemoteBrowserEntry: Decodable, Identifiable, Hashable {
    let path: String
    let name: String
    let isDirectory: Bool
    let sizeBytes: Int64
    let modifiedAt: String?
    let etag: String?
    let assetId: String?
    let mediaType: String?
    let thumbnailSource: String?
    let coverAssetId: String?
    var durationSeconds: Int64? = nil
    var progressSeconds: Double? = nil
    var favorite: Bool? = nil
    var thumbnailAssetId: String? = nil

    var indexedAssetId: String? {
        guard let assetId, !assetId.isEmpty, !assetId.hasPrefix("raw:") else { return nil }
        return assetId
    }

    var previewAssetId: String? { thumbnailAssetId ?? coverAssetId ?? indexedAssetId }

    var id: String { path }

    var isImage: Bool {
        if mediaType == "image" || mediaType == "comicPage" { return true }
        let ext = (name as NSString).pathExtension.lowercased()
        return ["jpg", "jpeg", "png", "webp", "gif", "heic", "bmp"].contains(ext)
    }

    var isVideo: Bool {
        if mediaType == "video" { return true }
        let ext = (name as NSString).pathExtension.lowercased()
        return ["mp4", "mkv", "mov", "avi", "wmv", "flv", "webm", "m4v", "ts"].contains(ext)
    }
    var isComicArchive: Bool { mediaType == "comicArchive" || mediaType == "pdf" }

    var symbol: String {
        if isDirectory { return "folder.fill" }
        if isVideo { return "play.rectangle.fill" }
        if isComicArchive { return "book.closed.fill" }
        if isImage { return "photo.fill" }
        return "doc.fill"
    }
}

struct RemoteBrowserPage: Decodable {
    let items: [RemoteBrowserEntry]
    let nextCursor: String?
    let fromLocalCache: Bool?
    let syncSummary: DirectorySyncSummary?
}

struct DirectorySyncSummary: Decodable {
    let added: Int
    let updated: Int
    let removed: Int
    let total: Int
}

struct AssetThumbnail: Decodable {
    let mimeType: String
    let dataBase64: String
}

struct ComicArchivePageInfo: Decodable {
    let index: Int
    let name: String
}

struct ComicArchiveInfo: Decodable {
    let pages: [ComicArchivePageInfo]
}

// MARK: - 媒体资产 / 短视频

struct LibraryAsset: Decodable, Identifiable {
    let id: String
    let rootId: String?
    let fileName: String
    let parentPath: String
    let remotePath: String
    let mediaType: String
    let sizeBytes: Int64
    let durationSeconds: Int64?
    let authorName: String?
    let authorId: String?
    let thumbnailAssetId: String?
}

struct ShortVideoFeedPage: Decodable {
    let items: [LibraryAsset]
    let nextCursor: String?
}

extension Notification.Name {
    static let pmlAlistSessionExpired = Notification.Name("pml.alist.session.expired")
}
