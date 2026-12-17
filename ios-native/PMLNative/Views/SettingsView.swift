import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel

    private enum OfflineDirectoryField: String, Identifiable {
        case inboxPath, movieDir, comicDir, creatorDir, galleryDir, collectionDir
        var id: String { rawValue }
    }

    @State private var cache: CacheStats?
    @State private var accel = AlistAccelConfig(
        enabled: false,
        apiUrl: "http://103.119.1.41:45112",
        username: "admin",
        password: nil,
        cd2Prefix: "/115open",
        alistPrefix: "/115"
    )
    @State private var accelMessage = ""
    @State private var translateConfig = MovieTranslateConfig(endpoint: "", apiKey: "", model: "")
    @State private var translateMessage = ""
    @State private var testingTranslate = false
    @State private var translateTestResult: MovieTranslateTestResult?
    @State private var cacheMessage = ""
    @State private var historyMessage = ""
    @State private var selfCheckMessage = ""
    @State private var checkingServer = false
    @State private var pendingPath = ""
    @State private var pendingMessage = ""
    @State private var savingPendingPath = false
    @State private var pickingPendingPath = false
    @State private var offlineInboxPath = ""
    @State private var offlineMovieDir = ""
    @State private var offlineComicDir = ""
    @State private var offlineCreatorDir = ""
    @State private var offlineGalleryDir = ""
    @State private var offlineCollectionDir = ""
    @State private var offlineMessage = ""
    @State private var offlineConfigLoaded: OfflineDownloadConfig?
    @State private var offlineFolderField: OfflineDirectoryField?
    @AppStorage("pml.privacy.shield") private var privacyShieldEnabled = true

    var body: some View {
        Form {
            Section("服务器连接") {
                NavigationLink {
                    RuntimeModeView(settings: model.settings)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text("服务器与直连配置")
                            Spacer()
                            Text(model.isConfigured ? "已配置" : "未配置")
                                .font(.caption)
                                .foregroundStyle(model.isConfigured ? .green : .orange)
                        }
                        Text(model.settings.serverURL)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            Section("多模块资料库") {
                NavigationLink {
                    LibraryModulesSettingsView()
                } label: {
                    Label("五大模块路径与同步", systemImage: "square.stack.3d.up.fill")
                }
                NavigationLink {
                    ScanCenterView()
                } label: {
                    Label("扫描与索引中心", systemImage: "arrow.triangle.2.circlepath")
                }
            }

            Section("隐私安全") {
                Toggle("多任务后台防窥遮罩", isOn: $privacyShieldEnabled)
                Text("开启后，切入系统多任务卡片或锁屏时自动以模糊保护层遮盖敏感画面，防止窥屏。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            accelSection
            translateSection
            pendingSection
            offlineDownloadSection
            cacheSection
            historySection
            diagnosticSection
            aboutSection
        }
        .navigationTitle("设置")
        .task { await load() }
    }

    private var diagnosticSection: some View {
        Section("服务器诊断") {
            LabeledContent("当前连接", value: model.coreStatusText)
            Button {
                Task { await runSelfCheck() }
            } label: {
                HStack {
                    Label(checkingServer ? "正在检测…" : "运行服务器自检", systemImage: "waveform.path.ecg")
                    Spacer()
                    if checkingServer { ProgressView() }
                }
            }
            .disabled(checkingServer)
            if !selfCheckMessage.isEmpty {
                Text(selfCheckMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func runSelfCheck() async {
        guard let client = model.apiClient else {
            selfCheckMessage = "❌ 未配置服务器地址"
            return
        }
        checkingServer = true
        defer { checkingServer = false }
        let start = Date()
        do {
            let status = try await client.health()
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            let modules = (try? await client.listLibraryModules()) ?? []
            selfCheckMessage = "✅ \(status)（\(ms)ms）· 已载入 \(modules.count) 个资料库模块 · \(client.configuration.baseURL.absoluteString)"
        } catch {
            selfCheckMessage = "❌ \(error.localizedDescription)"
        }
    }

    private var accelSection: some View {
        Section {
            Toggle("启用 115 加速", isOn: $accel.enabled)
            TextField("AList 地址（http://IP:5244）", text: $accel.apiUrl)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            TextField("账号", text: $accel.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("密码", text: accelPasswordBinding)
            TextField("CD2 路径前缀", text: $accel.cd2Prefix)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("AList 路径前缀", text: $accel.alistPrefix)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            Button("保存加速配置") { Task { await saveAccel() } }
            Button("测试加速连接") { Task { await testAccel() } }

            if !accelMessage.isEmpty {
                Text(accelMessage).font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("服务端 115 直连加速")
        } footer: {
            Text("配置后服务端会通过 AList 解析 115 直链，避开跨境中转带宽。")
        }
    }

    private var translateSection: some View {
        Section {
            Text("影视 / 漫画通用")
                .font(.subheadline.weight(.semibold))
            TextField("API 地址（留空默认智谱 GLM-4-Flash）", text: $translateConfig.endpoint)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            TextField("模型（如 glm-4-flash / gpt-4o-mini）", text: $translateConfig.model)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("API Key（留空自动走免费翻译兜底）", text: $translateConfig.apiKey)
            Button("保存标题翻译配置") { Task { await saveTranslateConfig() } }
            Button {
                Task { await testTranslateEngine() }
            } label: {
                HStack {
                    Text(testingTranslate ? "正在检测翻译引擎…" : "检测翻译引擎可用性")
                    if testingTranslate {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(testingTranslate)
            if let result = translateTestResult {
                VStack(alignment: .leading, spacing: 4) {
                    Text(result.ok ? "可用 · \(result.activeEngine) (\(result.latencyMs)ms)" : "翻译引擎不可用")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(result.ok ? (result.error == nil ? .green : .orange) : .red)
                    if !result.sampleOutput.isEmpty {
                        Text("测试译文：\(result.sampleInput) → \(result.sampleOutput)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text("LLM：\(result.llmMessage) · Google：\(result.googleOk ? "可用" : "不可达") · MyMemory：\(result.mymemoryOk ? "可用" : "不可达")")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if let err = result.error, !err.isEmpty {
                        Text(err)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
            }
            if !translateMessage.isEmpty {
                Text(translateMessage).font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("影视 / 漫画通用翻译引擎（可选）")
        } footer: {
            Text("可填写 GLM / OpenAI 兼容接口密钥，留空则自动使用 Google → MyMemory 免费翻译。")
        }
    }

    private var pendingSection: some View {
        Section("待收纳整理") {
            TextField("待收纳目录，留空可清除", text: $pendingPath)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("选择待收纳目录") { pickingPendingPath = true }
            Button("保存待收纳目录") { Task { await savePendingPath() } }
            if !pendingMessage.isEmpty {
                Text(pendingMessage).font(.caption).foregroundStyle(.secondary)
            }
        }
        .disabled(savingPendingPath)
        .sheet(isPresented: $pickingPendingPath) {
            CloudFolderPickerSheet(title: "选择待收纳目录", initialPath: pendingPath.isEmpty ? "/" : pendingPath) {
                pendingPath = $0
            }
            .environmentObject(model)
        }
    }

    private func savePendingPath() async {
        guard let client = model.apiClient, !savingPendingPath else { return }
        savingPendingPath = true
        defer { savingPendingPath = false }
        do {
            let current = try await client.curatorConfig()
            let path = pendingPath.trimmingCharacters(in: .whitespacesAndNewlines)
            try await client.saveCuratorConfig(pendingPath: path, filterWords: current.filterWords)
            pendingPath = path
            pendingMessage = path.isEmpty ? "待收纳目录已清除" : "待收纳目录已保存"
        } catch {
            pendingMessage = error.localizedDescription
        }
    }

    private var offlineDownloadSection: some View {
        Section("离线下载位置与归档目录") {
            offlinePathRow("离线下载收件箱", path: offlineInboxPath, field: .inboxPath)
            if let config = offlineConfigLoaded {
                LabeledContent("回收站", value: config.trashPath)
            }
            offlinePathRow("影视归档目录", path: offlineMovieDir, field: .movieDir)
            offlinePathRow("漫画归档目录", path: offlineComicDir, field: .comicDir)
            offlinePathRow("创作者归档目录", path: offlineCreatorDir, field: .creatorDir)
            offlinePathRow("图集归档目录", path: offlineGalleryDir, field: .galleryDir)
            offlinePathRow("合集归档目录", path: offlineCollectionDir, field: .collectionDir)
            Button("保存离线目录") {
                Task { await saveOfflineConfig() }
            }
            if !offlineMessage.isEmpty {
                Text(offlineMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .sheet(item: $offlineFolderField) { field in
            CloudFolderPickerSheet(
                title: "选择离线目录",
                initialPath: offlinePath(for: field).isEmpty ? "/115open" : offlinePath(for: field)
            ) { picked in
                setOfflinePath(picked, for: field)
            }
            .environmentObject(model)
        }
    }

    private func offlinePathRow(
        _ label: String,
        path: String,
        field: OfflineDirectoryField
    ) -> some View {
        Button {
            offlineFolderField = field
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Text(label)
                    .foregroundStyle(.primary)
                Spacer()
                Text(path.isEmpty ? "未设置" : path)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    private func offlinePath(for field: OfflineDirectoryField) -> String {
        switch field {
        case .inboxPath: return offlineInboxPath
        case .movieDir: return offlineMovieDir
        case .comicDir: return offlineComicDir
        case .creatorDir: return offlineCreatorDir
        case .galleryDir: return offlineGalleryDir
        case .collectionDir: return offlineCollectionDir
        }
    }

    private func setOfflinePath(_ path: String, for field: OfflineDirectoryField) {
        switch field {
        case .inboxPath: offlineInboxPath = path
        case .movieDir: offlineMovieDir = path
        case .comicDir: offlineComicDir = path
        case .creatorDir: offlineCreatorDir = path
        case .galleryDir: offlineGalleryDir = path
        case .collectionDir: offlineCollectionDir = path
        }
    }

    private var cacheSection: some View {
        Section("服务端缓存") {
            if let cache {
                LabeledContent("封面缓存", value: pmlFormatBytes(cache.thumbnailBytes))
                LabeledContent("漫画缓存", value: pmlFormatBytes(cache.comicBytes))
                LabeledContent("数据库", value: pmlFormatBytes(cache.databaseBytes))
                LabeledContent("短视频缓存", value: pmlFormatBytes(cache.shortVideoCacheBytes))
                LabeledContent("已索引", value: "\(cache.totalIndexedFiles) 文件 / \(cache.totalIndexedDirectories) 目录")
            } else {
                Text("统计加载中…").foregroundStyle(.secondary)
            }
            Button("清理封面缓存") { Task { await clear(target: "thumbnails") } }
            Button("清理漫画缓存") { Task { await clear(target: "comics") } }
            Button("清理短视频缓存") { Task { await clear(target: "shortVideoFiles") } }

            if !cacheMessage.isEmpty {
                Text(cacheMessage).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var historySection: some View {
        Section("播放") {
            Button("清除播放记录", role: .destructive) {
                Task {
                    guard let client = model.apiClient else { return }
                    try? await client.clearPlaybackHistory()
                    historyMessage = "播放记录已清除"
                }
            }
            if !historyMessage.isEmpty {
                Text(historyMessage).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var aboutSection: some View {
        Section("关于") {
            LabeledContent("版本", value: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.2.0")
            LabeledContent("运行模式", value: "纯服务器模式")
        }
    }

    private var accelPasswordBinding: Binding<String> {
        Binding(
            get: { accel.password ?? "" },
            set: { accel.password = $0.isEmpty ? nil : $0 }
        )
    }

    private func load() async {
        guard let client = model.apiClient else { return }
        do {
            let config = try await client.curatorConfig()
            pendingPath = config.pendingPath ?? ""
        } catch {
            pendingMessage = error.localizedDescription
        }
        cache = try? await client.cacheStats()
        if let value = try? await client.alistAccelConfig() {
            accel = value
        }
        if let tcfg = try? await client.getMovieTranslateConfig() {
            translateConfig = tcfg
        }
        if let config = try? await client.getOfflineDownloadConfig() {
            offlineConfigLoaded = config
            offlineInboxPath = config.inboxPath
            offlineMovieDir = config.movieDir
            offlineComicDir = config.comicDir
            offlineCreatorDir = config.creatorDir
            offlineGalleryDir = config.galleryDir
            offlineCollectionDir = config.collectionDir
        }
    }

    private func saveOfflineConfig() async {
        guard let client = model.apiClient else { return }
        let previousInbox = offlineConfigLoaded?.inboxPath
        do {
            let config = try await client.saveOfflineDownloadConfig(
                inboxPath: offlineInboxPath,
                movieDir: offlineMovieDir,
                comicDir: offlineComicDir,
                galleryDir: offlineGalleryDir,
                creatorDir: offlineCreatorDir,
                collectionDir: offlineCollectionDir
            )
            offlineConfigLoaded = config
            offlineInboxPath = config.inboxPath
            offlineMovieDir = config.movieDir
            offlineComicDir = config.comicDir
            offlineCreatorDir = config.creatorDir
            offlineGalleryDir = config.galleryDir
            offlineCollectionDir = config.collectionDir
            offlineMessage = previousInbox != nil && previousInbox != config.inboxPath
                ? "目录已保存，收件箱变更后旧快照已清理"
                : "离线目录已保存"
        } catch {
            offlineMessage = "保存失败：" + error.localizedDescription
        }
    }
    private func saveTranslateConfig() async {
        guard let client = model.apiClient else { return }
        do {
            try await client.saveMovieTranslateConfig(translateConfig)
            translateMessage = "标题翻译引擎配置已保存"
        } catch {
            translateMessage = error.localizedDescription
        }
    }

    private func testTranslateEngine() async {
        guard let client = model.apiClient else { return }
        testingTranslate = true
        translateTestResult = nil
        translateMessage = ""
        defer { testingTranslate = false }
        do {
            translateTestResult = try await client.testMovieTranslateEngine(translateConfig)
        } catch {
            translateMessage = "检测失败：\(error.localizedDescription)"
        }
    }

    private func saveAccel() async {
        guard let client = model.apiClient else { return }
        do {
            try await client.saveAlistAccelConfig(accel)
            accelMessage = "115 加速配置已保存"
        } catch {
            accelMessage = error.localizedDescription
        }
    }

    private func testAccel() async {
        guard let client = model.apiClient else { return }
        do {
            let result = try await client.testAlistAccel(accel)
            accelMessage = result.ok ? "加速连接正常：\(result.message)" : "加速连接失败：\(result.message)"
        } catch {
            accelMessage = error.localizedDescription
        }
    }

    private func clear(target: String) async {
        guard let client = model.apiClient else { return }
        do {
            try await client.clearCache(target: target)
            cacheMessage = "缓存已清理"
            await load()
        } catch {
            cacheMessage = error.localizedDescription
        }
    }
}
