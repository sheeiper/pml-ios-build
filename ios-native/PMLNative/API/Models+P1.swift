import Foundation

// MARK: - P1 整理

struct CuratorConfig: Decodable {
    let pendingPath: String?
    let filterWords: [String]
}

struct CurateMoveItemResult: Decodable {
    let success: Bool
    let status: String
    let message: String
    let sourcePath: String
    let targetPath: String
}

struct CurateBatchMoveResult: Decodable {
    let successCount: Int
    let skippedCount: Int
    let failedCount: Int
    let aborted: Bool
    let abortReason: String?
    let results: [CurateMoveItemResult]
}
