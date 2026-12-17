import Foundation

extension PMLAPIClient {
    // MARK: 收纳入库

    func curatorConfig() async throws -> CuratorConfig {
        try await command("get_curator_config")
    }

    func startCurateMoveJob(
        projectPath: String,
        projectName: String,
        items: [(source: String, target: String, isDirectory: Bool)],
        delayMs: Int = 1300
    ) async throws -> CurateMoveJobSnapshot {
        let payload = items.map { item -> [String: Any] in
            [
                "sourcePath": item.source,
                "targetPath": item.target,
                "isDirectory": item.isDirectory,
            ]
        }
        return try await command(
            "start_curate_move_job",
            arguments: [
                "projectPath": projectPath,
                "projectName": projectName,
                "items": payload,
                "delayMs": delayMs,
            ]
        )
    }

    func listCurateMoveJobs() async throws -> [CurateMoveJobSnapshot] {
        try await command("list_curate_move_jobs")
    }

    func cancelCurateMoveJob(jobId: String) async throws -> CurateMoveJobSnapshot {
        try await command("cancel_curate_move_job", arguments: ["jobId": jobId])
    }

    func saveCuratorConfig(pendingPath: String?, filterWords: [String]) async throws {
        var arguments: [String: Any] = ["filterWords": filterWords]
        if let pendingPath { arguments["pendingPath"] = pendingPath }
        try await perform("save_curator_config", arguments: arguments)
    }

    func curateMoveItem(sourcePath: String, targetPath: String, isDirectory: Bool) async throws -> CurateMoveItemResult {
        try await command(
            "curate_move_item",
            arguments: [
                "sourcePath": sourcePath,
                "targetPath": targetPath,
                "isDirectory": isDirectory,
            ]
        )
    }

    func curateBatchMove(_ items: [(source: String, target: String, isDirectory: Bool)]) async throws -> CurateBatchMoveResult {
        let payload = items.map { item -> [String: Any] in
            [
                "sourcePath": item.source,
                "targetPath": item.target,
                "isDirectory": item.isDirectory,
            ]
        }
        return try await command(
            "curate_batch_move",
            arguments: ["items": payload, "delayMs": 120]
        )
    }

    func deleteEmptyPendingBatch(batchPath: String) async throws {
        try await perform("delete_empty_pending_batch", arguments: ["batchPath": batchPath])
    }

    func deleteCurateFile(filePath: String) async throws {
        try await perform("curate_delete_file", arguments: ["filePath": filePath])
    }

    func renameCurateEntry(sourcePath: String, targetPath: String, isDirectory: Bool) async throws {
        _ = try await curateMoveItem(sourcePath: sourcePath, targetPath: targetPath, isDirectory: isDirectory)
    }

    func rawMediaURL(remotePath: String) async throws -> URL {
        let raw: String = try await command("open_raw_media_source", arguments: ["remotePath": remotePath])
        return try resolve(raw)
    }

    func libraryAssets(
        moduleId: String? = nil,
        filter: String = "all",
        query: String? = nil,
        parentPath: String? = nil,
        collectionId: String? = nil,
        authorId: String? = nil,
        limit: Int = 200,
        offset: Int = 0
    ) async throws -> [LibraryAsset] {
        var arguments: [String: Any] = ["filter": filter, "limit": limit, "offset": offset]
        if let moduleId { arguments["moduleId"] = moduleId }
        if let query { arguments["query"] = query }
        if let parentPath { arguments["parentPath"] = parentPath }
        if let collectionId { arguments["collectionId"] = collectionId }
        if let authorId { arguments["authorId"] = authorId }
        return try await command("list_library_assets", arguments: arguments)
    }

    // MARK: 作者 / 封面

    func updateAuthorAliases(authorId: String, aliases: [String]) async throws {
        try await perform("update_author_aliases", arguments: ["authorId": authorId, "aliases": aliases])
    }

    func setDirectoryCover(rootId: String, remotePath: String, coverAssetId: String) async throws {
        try await perform(
            "set_directory_cover",
            arguments: [
                "rootId": rootId,
                "remotePath": remotePath,
                "coverAssetId": coverAssetId,
            ]
        )
    }

    func setComicCoverPage(assetId: String, pageIndex: Int) async throws -> String {
        try await command(
            "set_comic_cover_page",
            arguments: ["assetId": assetId, "pageIndex": pageIndex]
        )
    }
}
