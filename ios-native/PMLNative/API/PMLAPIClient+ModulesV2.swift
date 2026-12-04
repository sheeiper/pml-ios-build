import Foundation

// MARK: - V2 多模块 API（创作者 / 合集 / 图集 / 模块管理）

extension PMLAPIClient {
    // MARK: 缩略图与封面地址规则

    /// 统一解析 V2 封面/缩略图 URL：
    /// - 显式上传封面（author_* / banner_*）：`/api/covers/{id}/{id}.jpg`
    /// - 图集压缩包（isArchive == true）：`/api/comic-pages/{id}/0`
    /// - 普通视频/图片资产（asset-*）：`/thumbnail/thumb_{id}`（必须带 thumb_ 前缀）
    func v2CoverURL(assetId: String?, isArchive: Bool = false, pageIndex: Int = 0) -> URL? {
        guard let raw = assetId?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if raw.hasPrefix("author_") || raw.hasPrefix("banner_") {
            let encoded = raw.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? raw
            return URL(string: "/api/covers/\(encoded)/\(encoded).jpg", relativeTo: configuration.baseURL)?.absoluteURL
        }
        if isArchive {
            return comicPageURL(assetId: raw, pageIndex: pageIndex, thumb: true)
        }
        let key = raw.hasPrefix("thumb_") ? raw : "thumb_\(raw)"
        let encoded = key.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? key
        return URL(string: "/thumbnail/\(encoded)", relativeTo: configuration.baseURL)?.absoluteURL
    }

    // MARK: 多模块配置与扫描

    func listLibraryModules() async throws -> [LibraryModuleInfo] {
        try await command("list_library_modules")
    }

    func upsertLibraryModule(
        id: String,
        kind: String,
        name: String,
        remotePath: String,
        remotePaths: [String]? = nil,
        domain: String? = nil,
        enabled: Bool? = nil,
        sortOrder: Int64? = nil
    ) async throws -> LibraryModuleInfo {
        var args: [String: Any] = [
            "id": id,
            "kind": kind,
            "name": name,
            "remotePath": remotePath,
        ]
        if let remotePaths { args["remotePaths"] = remotePaths }
        if let domain { args["domain"] = domain }
        if let enabled { args["enabled"] = enabled }
        if let sortOrder { args["sortOrder"] = sortOrder }
        return try await command("upsert_library_module", arguments: args)
    }

    func scanLibraryModule(moduleId: String, full: Bool = false) async throws -> ModuleScanResult {
        try await command("scan_library_module", arguments: ["moduleId": moduleId, "full": full])
    }

    func rebuildModuleIndexes(moduleId: String? = nil) async throws -> [ModuleRebuildSummary] {
        var args: [String: Any] = [:]
        if let moduleId, !moduleId.isEmpty { args["moduleId"] = moduleId }
        return try await command("rebuild_module_indexes", arguments: args)
    }

    // MARK: 漫画库 V1

    func rebuildComicLibrary() async throws -> ComicLibraryStats {
        try await command("rebuild_comic_library")
    }

    func getComicLibraryStats() async throws -> ComicLibraryStats {
        try await command("get_comic_library_stats")
    }

    func queryComicLibrary(
        query: String? = nil,
        category: String? = nil,
        year: String? = nil,
        author: String? = nil,
        parody: String? = nil,
        tag: String? = nil,
        language: String = "all",
        readStatus: String = "all",
        onlySeries: Bool = false,
        onlyUncensored: Bool = false,
        onlyFullColor: Bool = false,
        onlyDl: Bool = false,
        onlyFavorites: Bool = false,
        sort: String? = nil,
        limit: Int = 48,
        offset: Int = 0
    ) async throws -> ComicLibraryPage {
        var args: [String: Any] = [
            "language": language,
            "readStatus": readStatus,
            "onlySeries": onlySeries,
            "onlyUncensored": onlyUncensored,
            "onlyFullColor": onlyFullColor,
            "onlyDl": onlyDl,
            "onlyFavorites": onlyFavorites,
            "limit": limit,
            "offset": offset,
        ]
        if let query, !query.isEmpty { args["query"] = query }
        if let category, !category.isEmpty { args["category"] = category }
        if let year, !year.isEmpty { args["year"] = year }
        if let author, !author.isEmpty { args["author"] = author }
        if let parody, !parody.isEmpty { args["parody"] = parody }
        if let tag, !tag.isEmpty { args["tag"] = tag }
        if let sort, !sort.isEmpty { args["sort"] = sort }
        return try await command("query_comic_library", arguments: args)
    }

    func saveComicReadingProgress(
        workId: String,
        volumeId: String,
        assetId: String,
        currentPage: Int64,
        totalPages: Int64
    ) async throws {
        try await perform("save_comic_reading_progress", arguments: [
            "workId": workId,
            "volumeId": volumeId,
            "assetId": assetId,
            "currentPage": currentPage,
            "totalPages": totalPages,
        ])
    }

    func listContinueReadingComics(limit: Int = 12) async throws -> [ComicWorkItem] {
        try await command("list_continue_reading_comics", arguments: ["limit": limit])
    }

    func setComicWorkCover(workId: String, pageIndex: Int, assetId: String? = nil) async throws -> ComicWorkItem {
        var args: [String: Any] = ["workId": workId, "pageIndex": pageIndex]
        if let assetId, !assetId.isEmpty { args["assetId"] = assetId }
        return try await command("set_comic_work_cover", arguments: args)
    }

    func translateComicTitle(
        workId: String,
        manualTitle: String? = nil,
        clear: Bool = false,
        saveToDb: Bool = true
    ) async throws -> ComicTranslateResult {
        var args: [String: Any] = [
            "workId": workId,
            "clear": clear,
            "saveToDb": saveToDb,
        ]
        if let manualTitle, !manualTitle.isEmpty { args["manualTitle"] = manualTitle }
        return try await command("translate_comic_title", arguments: args)
    }

    func translateComicTitlesBatch(
        workIds: [String],
        saveToDb: Bool = true
    ) async throws -> ComicBatchTranslateResult {
        try await command(
            "translate_comic_titles_batch",
            arguments: ["workIds": workIds, "saveToDb": saveToDb]
        )
    }

    func getOnlineComicConfig() async throws -> OnlineComicConfigView {
        try await command("get_online_comic_config")
    }

    func saveOnlineComicConfig(
        jmDomains: [String]? = nil,
        jmImageDomains: [String]? = nil,
        picaEmail: String? = nil,
        picaPassword: String? = nil,
        picaChannel: String? = nil,
        comicSaveDir: String? = nil,
        gallerySaveDir: String? = nil,
        autoSyncAfterDownload: Bool? = nil
    ) async throws -> OnlineComicConfigView {
        var args: [String: Any] = [:]
        if let jmDomains { args["jmDomains"] = jmDomains }
        if let jmImageDomains { args["jmImageDomains"] = jmImageDomains }
        if let picaEmail { args["picaEmail"] = picaEmail }
        if let picaPassword, !picaPassword.isEmpty { args["picaPassword"] = picaPassword }
        if let picaChannel { args["picaChannel"] = picaChannel }
        if let comicSaveDir, !comicSaveDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args["comicSaveDir"] = comicSaveDir
        }
        if let gallerySaveDir, !gallerySaveDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args["gallerySaveDir"] = gallerySaveDir
        }
        if let autoSyncAfterDownload { args["autoSyncAfterDownload"] = autoSyncAfterDownload }
        return try await command("save_online_comic_config", arguments: args)
    }

    func browseOnlineComics(
        source: String,
        mode: String? = nil,
        query: String? = nil,
        category: String? = nil,
        sort: String? = nil,
        page: Int = 1
    ) async throws -> OnlineComicPageResult {
        var args: [String: Any] = ["source": source, "page": page]
        if let mode, !mode.isEmpty { args["mode"] = mode }
        if let query, !query.isEmpty { args["query"] = query }
        if let category, !category.isEmpty, category != "全部" { args["category"] = category }
        if let sort, !sort.isEmpty { args["sort"] = sort }
        return try await command("browse_online_comics", arguments: args)
    }

    func listOnlineComicCategories(source: String) async throws -> [String] {
        try await command("list_online_comic_categories", arguments: ["source": source])
    }

    func toggleOnlineComicFavorite(source: String, comicId: String) async throws -> Bool {
        try await command("toggle_online_comic_favorite", arguments: ["source": source, "comicId": comicId])
    }

    func searchComicMagnets(query: String) async throws -> [ComicMagnetItem] {
        try await command("search_comic_magnets", arguments: ["query": query])
    }

    func getOnlineComicCbzDefaultDir() async throws -> CbzDefaultDirResponse {
        try await command("get_online_comic_cbz_default_dir")
    }

    func startOnlineComicCbz(
        source: String,
        comicId: String,
        chapterId: String,
        title: String,
        author: String? = nil,
        chapterName: String? = nil,
        targetDir: String? = nil,
        uploadToCloud: Bool = true,
        saveKind: String? = nil,
        coverUrl: String? = nil
    ) async throws -> CbzPackageTask {
        var args: [String: Any] = [
            "source": source,
            "comicId": comicId,
            "chapterId": chapterId,
            "title": title,
            "uploadToCloud": uploadToCloud,
        ]
        if let author, !author.isEmpty { args["author"] = author }
        if let chapterName, !chapterName.isEmpty { args["chapterName"] = chapterName }
        if let targetDir, !targetDir.isEmpty { args["targetDir"] = targetDir }
        if let saveKind, !saveKind.isEmpty { args["saveKind"] = saveKind }
        if let coverUrl, !coverUrl.isEmpty { args["coverUrl"] = coverUrl }
        return try await command("start_online_comic_cbz", arguments: args)
    }

    func getOnlineComicCbzStatus(taskId: String) async throws -> CbzPackageTask {
        try await command("get_online_comic_cbz_status", arguments: ["taskId": taskId])
    }

    func listOnlineComicDownloads(limit: Int = 100) async throws -> [CbzPackageTask] {
        try await command("list_online_comic_downloads", arguments: ["limit": limit])
    }

    func listDownloadedOnlineComics() async throws -> DownloadedOnlineComicsSummary {
        try await command("list_downloaded_online_comics")
    }

    func retryOnlineComicDownload(taskId: String) async throws -> CbzPackageTask {
        try await command("retry_online_comic_download", arguments: ["taskId": taskId])
    }

    func deleteOnlineComicDownload(taskId: String) async throws {
        try await perform("delete_online_comic_download", arguments: ["taskId": taskId])
    }

    func cancelOnlineComicDownload(taskId: String) async throws {
        try await perform("cancel_online_comic_download", arguments: ["taskId": taskId])
    }

    func clearFinishedOnlineComicDownloads(includeErrors: Bool = true) async throws {
        try await perform("clear_finished_online_comic_downloads", arguments: ["includeErrors": includeErrors])
    }

    func listInboxCleanRules() async throws -> [InboxCleanRule] {
        try await command("list_inbox_clean_rules")
    }

    func saveInboxCleanRule(
        id: String? = nil,
        ruleType: String,
        pattern: String,
        replacement: String = "",
        isRegex: Bool = false,
        maxSizeMb: UInt64? = nil,
        enabled: Bool = true,
        note: String = ""
    ) async throws -> InboxCleanRule {
        var args: [String: Any] = [
            "ruleType": ruleType,
            "pattern": pattern,
            "replacement": replacement,
            "isRegex": isRegex,
            "enabled": enabled,
            "note": note,
        ]
        if let id, !id.isEmpty { args["id"] = id }
        if let maxSizeMb { args["maxSizeMb"] = maxSizeMb }
        return try await command("save_inbox_clean_rule", arguments: args)
    }

    func deleteInboxCleanRule(id: String) async throws {
        try await command("delete_inbox_clean_rule", arguments: ["id": id])
    }

    func fsMkdir(parentPath: String, name: String) async throws -> FsEntryResult {
        try await command("fs_mkdir", arguments: ["parentPath": parentPath, "name": name])
    }

    func fsRename(path: String, newName: String) async throws -> FsEntryResult {
        try await command("fs_rename", arguments: ["path": path, "newName": newName])
    }

    func fsMove(paths: [String], targetDir: String) async throws -> FsBatchResult {
        try await command("fs_move", arguments: ["paths": paths, "targetDir": targetDir])
    }

    func fsDelete(paths: [String], permanent: Bool = false) async throws -> FsBatchResult {
        try await command("fs_delete", arguments: ["paths": paths, "permanent": permanent])
    }

    func searchAllMagnets(
        query: String,
        category: String = "all",
        sort: String = "seeders",
        sources: [String]? = nil,
        limit: Int = 80
    ) async throws -> MagnetSearchResponse {
        var args: [String: Any] = [
            "query": query,
            "category": category,
            "sort": sort,
            "limit": limit,
        ]
        if let sources, !sources.isEmpty { args["sources"] = sources }
        return try await command("search_all_magnets", arguments: args)
    }

    func inspectMagnetFiles(infoHash: String) async throws -> MagnetFilesResponse {
        try await command("inspect_magnet_files", arguments: ["infoHash": infoHash])
    }

    func getOfflineDownloadConfig() async throws -> OfflineDownloadConfig {
        try await command("get_offline_download_config")
    }

    func saveOfflineDownloadConfig(inboxPath: String) async throws -> OfflineDownloadConfig {
        try await command("save_offline_download_config", arguments: ["inboxPath": inboxPath])
    }

    func submitOfflineMagnet(
        magnet: String,
        title: String? = nil,
        targetDir: String? = nil,
        category: String? = nil
    ) async throws -> OfflineDownloadTask {
        var args: [String: Any] = ["magnet": magnet]
        if let title, !title.isEmpty { args["title"] = title }
        if let targetDir, !targetDir.isEmpty { args["targetDir"] = targetDir }
        if let category, !category.isEmpty { args["category"] = category }
        return try await command("submit_offline_magnet", arguments: args)
    }

    func listOfflineDownloadTasks(limit: Int = 30) async throws -> [OfflineDownloadTask] {
        try await command("list_offline_download_tasks", arguments: ["limit": limit])
    }

    func listOfflinedSignatures() async throws -> OfflinedSignaturesResponse {
        try await command("list_offlined_signatures", arguments: [:])
    }

    func deleteOfflineDownloadTask(id: String) async throws {
        try await command("delete_offline_download_task", arguments: ["id": id])
    }

    func getOfflineCloudStatus(page: Int = 1) async throws -> OfflineCloudStatusResponse {
        try await command("get_offline_cloud_status", arguments: ["page": page])
    }

    func submitOfflineMagnetsBatch(
        urlsText: String,
        targetDir: String? = nil,
        category: String? = nil
    ) async throws -> BatchOfflineSubmitResponse {
        var args: [String: Any] = ["urlsText": urlsText]
        if let targetDir, !targetDir.isEmpty { args["targetDir"] = targetDir }
        if let category, !category.isEmpty { args["category"] = category }
        return try await command("submit_offline_magnets_batch", arguments: args)
    }

    func saveOfflineDownloadConfig(
        inboxPath: String,
        movieDir: String? = nil,
        comicDir: String? = nil,
        galleryDir: String? = nil,
        creatorPendingDir: String? = nil,
        galleryPendingDir: String? = nil,
        comicPendingDir: String? = nil,
        collectionPendingDir: String? = nil
    ) async throws -> OfflineDownloadConfig {
        var args: [String: Any] = ["inboxPath": inboxPath]
        if let movieDir { args["movieDir"] = movieDir }
        if let comicDir { args["comicDir"] = comicDir }
        if let galleryDir { args["galleryDir"] = galleryDir }
        if let creatorPendingDir { args["creatorPendingDir"] = creatorPendingDir }
        if let galleryPendingDir { args["galleryPendingDir"] = galleryPendingDir }
        if let comicPendingDir { args["comicPendingDir"] = comicPendingDir }
        if let collectionPendingDir { args["collectionPendingDir"] = collectionPendingDir }
        return try await command("save_offline_download_config", arguments: args)
    }

    func scanOfflineInbox() async throws -> InboxScanResponse {
        try await command("scan_offline_inbox")
    }

    func getInboxOrganizeState() async throws -> InboxOrganizeState {
        try await command("get_inbox_organize_state")
    }

    func startInboxScan() async throws -> InboxOrganizeState {
        try await command("start_inbox_scan")
    }

    func recomputeInboxPlan() async throws -> InboxOrganizeState {
        try await command("recompute_inbox_plan")
    }

    func recomputeInboxItemCategory(itemPath: String, category: String) async throws -> InboxPlanItem {
        try await command("recompute_inbox_item_category", arguments: [
            "itemPath": itemPath,
            "category": category,
        ])
    }

    func enqueueInboxClean(items: [[String: Any]]) async throws -> InboxOrganizeState {
        try await command("enqueue_inbox_clean", arguments: ["items": items])
    }

    func clearFinishedInboxCleanJobs() async throws -> InboxOrganizeState {
        try await command("clear_finished_inbox_clean_jobs")
    }

    func executeInboxClean(
        itemPath: String,
        trashPaths: [String],
        fileRenames: [InboxFileRename]? = nil,
        flattenSourceDir: String? = nil,
        flattenWrapperDir: String? = nil,
        newName: String?
    ) async throws -> CleanInboxItemResponse {
        var args: [String: Any] = ["itemPath": itemPath, "trashPaths": trashPaths]
        if let fileRenames, !fileRenames.isEmpty {
            args["fileRenames"] = fileRenames.map { ["fullPath": $0.fullPath, "oldName": $0.oldName, "newName": $0.newName] }
        }
        if let flattenSourceDir, !flattenSourceDir.isEmpty { args["flattenSourceDir"] = flattenSourceDir }
        if let flattenWrapperDir, !flattenWrapperDir.isEmpty { args["flattenWrapperDir"] = flattenWrapperDir }
        if let newName, !newName.isEmpty { args["newName"] = newName }
        return try await command("execute_inbox_clean", arguments: args)
    }

    func archiveInboxItem(itemPath: String, category: String, targetDir: String? = nil) async throws -> ArchiveInboxItemResponse {
        var args: [String: Any] = ["itemPath": itemPath, "category": category]
        if let targetDir, !targetDir.isEmpty { args["targetDir"] = targetDir }
        return try await command("archive_inbox_item", arguments: args)
    }

    func listInboxTrash() async throws -> InboxTrashResponse {
        try await command("list_inbox_trash")
    }

    func restoreInboxTrash(paths: [String], targetDir: String) async throws -> RestoreInboxTrashResponse {
        try await command("restore_inbox_trash", arguments: ["paths": paths, "targetDir": targetDir])
    }

    func listCd2Folders(path: String? = nil) async throws -> Cd2FoldersResponse {
        var args: [String: Any] = [:]
        if let path, !path.isEmpty { args["path"] = path }
        return try await command("list_cd2_folders", arguments: args)
    }

    func createCd2Folder(parentPath: String, name: String) async throws -> Cd2FolderEntry {
        try await command("create_cd2_folder", arguments: ["parentPath": parentPath, "name": name])
    }

    func getOnlineComicDetail(source: String, comicId: String) async throws -> OnlineComicDetail {
        try await command("get_online_comic_detail", arguments: ["source": source, "comicId": comicId])
    }

    func getOnlineComicChapterPages(source: String, comicId: String, chapterId: String) async throws -> OnlineChapterPagesResult {
        try await command("get_online_comic_chapter_pages", arguments: [
            "source": source,
            "comicId": comicId,
            "chapterId": chapterId,
        ])
    }

    func onlineComicImageURL(relativePath: String) -> URL? {
        guard !relativePath.isEmpty else { return nil }
        if relativePath.hasPrefix("http") { return URL(string: relativePath) }
        return URL(string: configuration.baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + relativePath)
    }

    func searchComicOnlineSources(workId: String? = nil, query: String? = nil, useCoverHash: Bool = true) async throws -> [ComicExternalCandidate] {
        var args: [String: Any] = ["useCoverHash": useCoverHash]
        if let workId, !workId.isEmpty { args["workId"] = workId }
        if let query, !query.isEmpty { args["query"] = query }
        return try await command("search_comic_online_sources", arguments: args)
    }

    func applyComicExternalSource(workId: String, candidate: ComicExternalCandidate) async throws -> ComicWorkDetail {
        let data = try JSONEncoder().encode(candidate)
        let candObj = try JSONSerialization.jsonObject(with: data)
        return try await command("apply_comic_external_source", arguments: [
            "workId": workId,
            "candidate": candObj,
        ])
    }

    func startComicBatchScrape(useCoverHash: Bool = true) async throws -> ComicBatchProgress {
        try await command("start_comic_batch_scrape", arguments: ["useCoverHash": useCoverHash])
    }

    func stopComicBatchScrape() async throws -> ComicBatchProgress {
        try await command("stop_comic_batch_scrape")
    }

    func getComicBatchScrapeProgress() async throws -> ComicBatchProgress {
        try await command("get_comic_batch_scrape_progress")
    }

    func getComicWorkDetail(workId: String) async throws -> ComicWorkDetail {
        try await command("get_comic_work_detail", arguments: ["workId": workId])
    }

    func listComicAuthors(query: String? = nil, limit: Int = 200) async throws -> [ComicAuthorItem] {
        var args: [String: Any] = ["limit": limit]
        if let query, !query.isEmpty { args["query"] = query }
        return try await command("list_comic_authors", arguments: args)
    }

    func listComicFilterOptions() async throws -> ComicFilterOptions {
        try await command("list_comic_filter_options")
    }

    // MARK: 实体级收藏（影片 / 演员 / 创作者）

    func toggleEntityFavorite(type: EntityFavoriteType, entityId: String) async throws -> Bool {
        try await command("toggle_entity_favorite", arguments: [
            "entityType": type.rawValue,
            "entityId": entityId,
        ])
    }

    func listEntityFavoriteIds() async throws -> EntityFavoriteIds {
        try await command("list_entity_favorite_ids")
    }

    // MARK: 创作者 V2

    func listCreatorStudios() async throws -> [CreatorStudioStat] {
        try await command("list_creator_studios")
    }

    func listCreatorsV2(
        studio: String? = nil,
        query: String? = nil,
        sort: String = "count",
        onlyFavorites: Bool = false
    ) async throws -> [CreatorSummaryV2] {
        var args: [String: Any] = ["sort": sort]
        if let studio, !studio.isEmpty { args["studio"] = studio }
        if let query, !query.isEmpty { args["query"] = query }
        if onlyFavorites { args["onlyFavorites"] = true }
        return try await command("list_creators_v2", arguments: args)
    }

    func browseCreatorFolder(
        authorId: String,
        studio: String? = nil,
        subPath: String? = nil,
        query: String? = nil,
        sort: String = "name",
        limit: Int = 120,
        offset: Int = 0
    ) async throws -> CreatorFolderResponse {
        var args: [String: Any] = [
            "authorId": authorId,
            "sort": sort,
            "limit": limit,
            "offset": offset,
        ]
        if let studio, !studio.isEmpty { args["studio"] = studio }
        if let subPath, !subPath.isEmpty { args["subPath"] = subPath }
        if let query, !query.isEmpty { args["query"] = query }
        return try await command("browse_creator_folder", arguments: args)
    }

    func browseCreatorWorks(
        authorId: String,
        studio: String? = nil,
        filter: String = "all",
        group: String? = nil,
        q: String? = nil,
        sort: String = "recent",
        offset: Int = 0,
        limit: Int = 60
    ) async throws -> SmartWorksPage {
        var args: [String: Any] = [
            "authorId": authorId,
            "filter": filter,
            "sort": sort,
            "offset": offset,
            "limit": limit,
        ]
        if let studio, !studio.isEmpty { args["studio"] = studio }
        if let group, !group.isEmpty { args["group"] = group }
        if let q, !q.isEmpty { args["q"] = q }
        return try await command("browse_creator_works", arguments: args)
    }

    func updateCreatorProfile(
        authorId: String,
        aliases: [String]? = nil,
        bio: String? = nil,
        socialLinks: [String: String]? = nil
    ) async throws -> CreatorSummaryV2 {
        var args: [String: Any] = ["authorId": authorId]
        if let aliases { args["aliases"] = aliases }
        if let bio { args["bio"] = bio }
        if let socialLinks { args["socialLinks"] = socialLinks }
        return try await command("update_creator_profile", arguments: args)
    }

    func setAuthorAvatar(authorId: String, assetId: String) async throws {
        try await perform("set_author_avatar", arguments: ["authorId": authorId, "assetId": assetId])
    }

    func setAuthorBanner(authorId: String, assetId: String) async throws {
        try await perform("set_author_banner", arguments: ["authorId": authorId, "assetId": assetId])
    }

    func listCreatorMergeSuggestions() async throws -> [CreatorMergeSuggestion] {
        try await command("list_creator_merge_suggestions")
    }

    func ignoreCreatorMergePair(authorIdA: String, authorIdB: String) async throws {
        try await perform(
            "ignore_creator_merge_pair",
            arguments: ["authorIdA": authorIdA, "authorIdB": authorIdB]
        )
    }

    func verifyCreatorMerge(
        keepAuthorId: String,
        mergedAuthorId: String,
        keepAlias: Bool = true
    ) async throws -> VerifyCreatorMergeResult {
        try await command(
            "verify_creator_merge",
            arguments: [
                "keepAuthorId": keepAuthorId,
                "mergedAuthorId": mergedAuthorId,
                "keepAlias": keepAlias,
            ]
        )
    }

    // MARK: 专题合集 V2

    func listCollectionChannels() async throws -> [CollectionChannelStat] {
        try await command("list_collection_channels")
    }

    func listCollectionAlbums(
        channel: String? = nil,
        query: String? = nil,
        sort: String = "count",
        limit: Int = 80,
        offset: Int = 0
    ) async throws -> CollectionAlbumsPage {
        var args: [String: Any] = [
            "sort": sort,
            "limit": limit,
            "offset": offset,
        ]
        if let channel, !channel.isEmpty { args["channel"] = channel }
        if let query, !query.isEmpty { args["query"] = query }
        return try await command("list_collection_albums", arguments: args)
    }

    func browseCollectionFolder(
        albumId: String,
        subPath: String? = nil,
        query: String? = nil,
        sort: String = "name",
        limit: Int = 120,
        offset: Int = 0
    ) async throws -> CollectionFolderResponse {
        var args: [String: Any] = [
            "albumId": albumId,
            "sort": sort,
            "limit": limit,
            "offset": offset,
        ]
        if let subPath, !subPath.isEmpty { args["subPath"] = subPath }
        if let query, !query.isEmpty { args["query"] = query }
        return try await command("browse_collection_folder", arguments: args)
    }

    func browseCollectionWorks(
        albumId: String? = nil,
        channel: String? = nil,
        filter: String = "all",
        group: String? = nil,
        q: String? = nil,
        sort: String = "recent",
        offset: Int = 0,
        limit: Int = 60
    ) async throws -> SmartWorksPage {
        var args: [String: Any] = [
            "filter": filter,
            "sort": sort,
            "offset": offset,
            "limit": limit,
        ]
        if let albumId, !albumId.isEmpty { args["albumId"] = albumId }
        if let channel, !channel.isEmpty { args["channel"] = channel }
        if let group, !group.isEmpty { args["group"] = group }
        if let q, !q.isEmpty { args["q"] = q }
        return try await command("browse_collection_works", arguments: args)
    }

    func setCollectionCover(albumId: String, assetId: String?) async throws -> CollectionAlbumV2 {
        var args: [String: Any] = ["albumId": albumId]
        if let assetId, !assetId.isEmpty {
            args["assetId"] = assetId
        } else {
            args["assetId"] = NSNull()
        }
        return try await command("set_collection_cover", arguments: args)
    }

    // MARK: 写真图集 V2

    func listGalleryModels() async throws -> [GalleryModelStat] {
        try await command("list_gallery_models")
    }

    func listGallerySets(
        modelName: String? = nil,
        query: String? = nil,
        sort: String = "count",
        kindFilter: String? = nil,
        limit: Int = 80,
        offset: Int = 0
    ) async throws -> GallerySetsPage {
        var args: [String: Any] = [
            "sort": sort,
            "limit": limit,
            "offset": offset,
        ]
        if let modelName, !modelName.isEmpty { args["modelName"] = modelName }
        if let query, !query.isEmpty { args["query"] = query }
        if let kindFilter, !kindFilter.isEmpty, kindFilter != "all" { args["kindFilter"] = kindFilter }
        return try await command("list_gallery_sets", arguments: args)
    }

    func setGallerySetCover(setId: String, assetId: String? = nil, pageIndex: Int = 0) async throws -> GallerySetV2 {
        var args: [String: Any] = ["setId": setId, "pageIndex": pageIndex]
        if let assetId, !assetId.isEmpty { args["assetId"] = assetId }
        return try await command("set_gallery_set_cover", arguments: args)
    }

    func updateGallerySetMeta(setId: String, modelName: String? = nil, albumName: String? = nil) async throws -> GallerySetV2 {
        var args: [String: Any] = ["setId": setId]
        if let modelName { args["modelName"] = modelName }
        if let albumName { args["albumName"] = albumName }
        return try await command("update_gallery_set_meta", arguments: args)
    }

    func getGallerySetItems(setId: String) async throws -> [CreatorAssetV2] {
        try await command("get_gallery_set_items", arguments: ["setId": setId])
    }

    // MARK: - 增强模型托管（A2 按需下载，服务端零推理负载）

    func listEnhanceModels() async throws -> [EnhanceModelManifestItem] {
        guard var components = URLComponents(url: configuration.baseURL, resolvingAgainstBaseURL: false) else {
            throw APIError.badURL
        }
        components.path = "/api/enhance-models"
        components.query = nil
        guard let url = components.url else { throw APIError.badURL }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "GET"
        for (k, v) in basicAuthHeaders { req.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw APIError.malformedResponse
        }
        return try JSONDecoder().decode([EnhanceModelManifestItem].self, from: data)
    }

    func ensureServerEnhanceModel(id: String) async throws -> EnhanceModelManifestItem {
        guard var components = URLComponents(url: configuration.baseURL, resolvingAgainstBaseURL: false) else {
            throw APIError.badURL
        }
        components.path = "/api/enhance-models/\(id)/ensure"
        components.query = nil
        guard let url = components.url else { throw APIError.badURL }
        var req = URLRequest(url: url, timeoutInterval: 180)
        req.httpMethod = "POST"
        for (k, v) in basicAuthHeaders { req.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw APIError.malformedResponse }
        guard (200..<300).contains(http.statusCode) else {
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let msg = obj["error"] as? String, !msg.isEmpty {
                throw APIError.server(msg)
            }
            throw APIError.server(String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)")
        }
        return try JSONDecoder().decode(EnhanceModelManifestItem.self, from: data)
    }

    func enhanceModelFileURL(relativePath: String) -> URL? {
        let clean = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let pathOnly = clean.hasPrefix("/") ? clean : "/\(clean)"
        guard var components = URLComponents(url: configuration.baseURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.path = pathOnly
        components.query = nil
        return components.url
    }
}

struct EnhanceModelFileInfo: Decodable, Hashable {
    let relPath: String
    let sizeBytes: UInt64
    let url: String
}

struct EnhanceModelManifestItem: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let description: String
    let scene: String
    let scale: Int
    let tileSize: Int
    let ready: Bool
    let totalBytes: UInt64
    let files: [EnhanceModelFileInfo]
}
