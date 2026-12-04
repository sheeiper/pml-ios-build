import Foundation
import SwiftUI

/// 在线漫画后台下载队列、预设目录配置与已下载状态共享 Store。
@MainActor
final class OnlineComicDownloadStore: ObservableObject {
    static let shared = OnlineComicDownloadStore()

    @Published private(set) var config: OnlineComicConfigView?
    @Published private(set) var tasks: [CbzPackageTask] = []
    @Published private(set) var downloadedComicKeys: Set<String> = []
    @Published private(set) var downloadedChapterKeys: Set<String> = []
    @Published private(set) var activeComicKeys: Set<String> = []
    @Published private(set) var activeChapterKeys: Set<String> = []
    @Published var lastNotice: String = ""

    private var pollTask: Task<Void, Never>?
    private var pollingClient: PMLAPIClient?

    private init() {}

    var activeCount: Int {
        tasks.filter { $0.status == "queued" || $0.status == "running" }.count
    }

    func comicKey(source: String, comicId: String) -> String {
        "\(source):\(comicId)"
    }

    func chapterKey(source: String, comicId: String, chapterId: String) -> String {
        "\(source):\(comicId):\(chapterId)"
    }

    func isComicDownloaded(source: String, comicId: String) -> Bool {
        downloadedComicKeys.contains(comicKey(source: source, comicId: comicId))
    }

    func isChapterDownloaded(source: String, comicId: String, chapterId: String) -> Bool {
        downloadedChapterKeys.contains(chapterKey(source: source, comicId: comicId, chapterId: chapterId))
    }

    func isComicActive(source: String, comicId: String) -> Bool {
        activeComicKeys.contains(comicKey(source: source, comicId: comicId))
    }

    func isChapterActive(source: String, comicId: String, chapterId: String) -> Bool {
        activeChapterKeys.contains(chapterKey(source: source, comicId: comicId, chapterId: chapterId))
    }

    func loadConfig(client: PMLAPIClient?) async {
        guard let client else { return }
        if let cfg = try? await client.getOnlineComicConfig() {
            config = cfg
        }
    }

    @discardableResult
    func saveConfig(
        client: PMLAPIClient,
        jmDomains: [String]? = nil,
        jmImageDomains: [String]? = nil,
        picaEmail: String? = nil,
        picaPassword: String? = nil,
        picaChannel: String? = nil,
        comicSaveDir: String? = nil,
        gallerySaveDir: String? = nil,
        autoSyncAfterDownload: Bool? = nil
    ) async throws -> OnlineComicConfigView {
        let updated = try await client.saveOnlineComicConfig(
            jmDomains: jmDomains,
            jmImageDomains: jmImageDomains,
            picaEmail: picaEmail,
            picaPassword: picaPassword,
            picaChannel: picaChannel,
            comicSaveDir: comicSaveDir,
            gallerySaveDir: gallerySaveDir,
            autoSyncAfterDownload: autoSyncAfterDownload
        )
        config = updated
        return updated
    }

    func refreshQueue(client: PMLAPIClient?) async {
        guard let client else { return }
        if let list = try? await client.listOnlineComicDownloads(limit: 120) {
            tasks = list
            recomputeActiveAndDoneFromTasks()
            if activeCount > 0 {
                ensurePolling(client: client)
            }
        }
    }

    func refreshDownloadedSummary(client: PMLAPIClient?) async {
        guard let client else { return }
        if let summary = try? await client.listDownloadedOnlineComics() {
            downloadedComicKeys = Set(summary.comicKeys)
            downloadedChapterKeys = Set(summary.chapterKeys)
            activeComicKeys = Set(summary.activeComicKeys)
            activeChapterKeys = Set(summary.activeChapterKeys)
        }
    }

    func refreshAll(client: PMLAPIClient?) async {
        guard let client else { return }
        await loadConfig(client: client)
        await refreshQueue(client: client)
        await refreshDownloadedSummary(client: client)
    }

    @discardableResult
    func enqueueChapter(
        client: PMLAPIClient,
        source: String,
        comicId: String,
        chapterId: String,
        title: String,
        author: String? = nil,
        chapterName: String? = nil,
        saveKind: String = "comic",
        coverUrl: String? = nil
    ) async throws -> CbzPackageTask {
        let uploadToCloud = saveKind != "local"
        let started = try await client.startOnlineComicCbz(
            source: source,
            comicId: comicId,
            chapterId: chapterId,
            title: title,
            author: author,
            chapterName: chapterName,
            targetDir: nil,
            uploadToCloud: uploadToCloud,
            saveKind: saveKind,
            coverUrl: coverUrl
        )
        upsertLocalTask(started)
        ensurePolling(client: client)
        return started
    }

    func enqueueChapters(
        client: PMLAPIClient,
        source: String,
        comicId: String,
        chapters: [OnlineComicChapter],
        title: String,
        author: String? = nil,
        saveKind: String = "comic",
        coverUrl: String? = nil
    ) async throws -> Int {
        var startedCount = 0
        let multi = chapters.count > 1
        for ch in chapters {
            let started = try await enqueueChapter(
                client: client,
                source: source,
                comicId: comicId,
                chapterId: ch.id,
                title: title,
                author: author,
                chapterName: multi ? ch.title : nil,
                saveKind: saveKind,
                coverUrl: coverUrl
            )
            _ = started
            startedCount += 1
        }
        let kindLabel = saveKind == "gallery" ? "图集" : "漫画"
        lastNotice = "已将「\(title)」(\(startedCount) 话) 加入后台下载（\(kindLabel)），可在「数据」页查看进度"
        return startedCount
    }

    func retry(client: PMLAPIClient, taskId: String) async throws {
        let restarted = try await client.retryOnlineComicDownload(taskId: taskId)
        tasks.removeAll { $0.taskId == taskId }
        upsertLocalTask(restarted)
        ensurePolling(client: client)
    }

    func delete(client: PMLAPIClient, taskId: String) async throws {
        try await client.deleteOnlineComicDownload(taskId: taskId)
        tasks.removeAll { $0.taskId == taskId }
        recomputeActiveAndDoneFromTasks()
    }

    func cancel(client: PMLAPIClient, taskId: String) async throws {
        try await client.cancelOnlineComicDownload(taskId: taskId)
        await refreshQueue(client: client)
    }

    func clearFinished(client: PMLAPIClient, includeErrors: Bool = true) async throws {
        try await client.clearFinishedOnlineComicDownloads(includeErrors: includeErrors)
        tasks.removeAll { $0.status == "done" || (includeErrors && $0.status == "error") }
        await refreshDownloadedSummary(client: client)
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        pollingClient = nil
    }

    private func upsertLocalTask(_ task: CbzPackageTask) {
        if let idx = tasks.firstIndex(where: { $0.taskId == task.taskId }) {
            tasks[idx] = task
        } else {
            tasks.insert(task, at: 0)
        }
        recomputeActiveAndDoneFromTasks()
    }

    private func recomputeActiveAndDoneFromTasks() {
        var nextActiveComics = Set<String>()
        var nextActiveChapters = Set<String>()
        for t in tasks {
            guard let s = t.source, !s.isEmpty, let c = t.comicId, !c.isEmpty, let ch = t.chapterId, !ch.isEmpty else {
                continue
            }
            let ck = comicKey(source: s, comicId: c)
            let chk = chapterKey(source: s, comicId: c, chapterId: ch)
            if t.status == "queued" || t.status == "running" {
                nextActiveComics.insert(ck)
                nextActiveChapters.insert(chk)
            } else if t.status == "done" {
                downloadedComicKeys.insert(ck)
                downloadedChapterKeys.insert(chk)
            }
        }
        activeComicKeys = nextActiveComics
        activeChapterKeys = nextActiveChapters
    }

    private func ensurePolling(client: PMLAPIClient) {
        pollingClient = client
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, let activeClient = self.pollingClient else { break }
                if let list = try? await activeClient.listOnlineComicDownloads(limit: 120) {
                    self.tasks = list
                    self.recomputeActiveAndDoneFromTasks()
                    if self.activeCount == 0 {
                        await self.refreshDownloadedSummary(client: activeClient)
                        break
                    }
                } else {
                    break
                }
            }
            self?.pollTask = nil
            self?.pollingClient = nil
        }
    }
}
