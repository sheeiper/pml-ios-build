import SwiftUI
import AVKit

private struct TelegramOfflineCategoryRequest: Identifiable {
    let id = UUID()
    let urls: [String]
    let title: String?
    let isBatch: Bool
}

/// Telegram 订阅流视图：
/// 专为 iOS 打造的纯净媒体消费中心，只显示用户在 Web/App 端订阅的精选频道。
/// 具备自动防广告过滤、相册合集聚合展示、评论区资源穿透与手势视频播放器联动。
struct TelegramFeedView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var offlineStore = OfflineHistoryStore.shared
    
    @State private var dialogs: [TelegramNativeDialog] = []
    @State private var subscribedDialogs: [TelegramNativeDialog] = []
    @State private var selectedDialog: TelegramNativeDialog?
    @State private var messages: [TelegramNativeMessage] = []
    
    @State private var loadingDialogs = false
    @State private var loadingMessages = false
    @State private var loadingOlder = false
    @State private var hasMoreOlder = true
    @State private var nextHistoricalOffsetId: Int64 = 0
    @State private var errorText: String?
    @State private var filterAds = true
    @State private var filterDuplicates = true
    @State private var showAllDialogsSheet = false
    @State private var showChannelFilterSheet = false
    @State private var currentConfig = TelegramNativeChannelConfig()
    
    // 浏览模式：由每个已订阅频道的配置决定，不在顶部频繁切换
    enum TelegramFeedMode: String, CaseIterable, Identifiable {
        case chat = "chat"
        case videos = "videos"
        case downloads = "downloads"
        var id: String { rawValue }
        var title: String {
            switch self {
            case .chat: return "对话框"
            case .videos: return "视频流"
            case .downloads: return "下载区"
            }
        }
        var shortTitle: String {
            switch self {
            case .chat: return "对话"
            case .videos: return "视频"
            case .downloads: return "下载"
            }
        }
    }

    private var activeFeedMode: TelegramFeedMode {
        TelegramFeedMode(rawValue: selectedDialog?.config?.mode ?? "chat") ?? .chat
    }

    @State private var initialAnchorVersion = 0
    @State private var pendingSubModes: [Int64: String] = [:]
    @State private var selectedDownloadMsgIds: Set<Int64> = []
    @State private var copiedLinksStore: Set<String> = {
        if let saved = UserDefaults.standard.stringArray(forKey: "pml_tg_copied_links") {
            return Set(saved)
        }
        return []
    }()
    @State private var offlineCategoryRequest: TelegramOfflineCategoryRequest?

    // 播放器状态
    @State private var activeVideoTarget: VideoTarget?
    @State private var activeImageTarget: ImageTarget?
    @State private var activeCommentsMsg: TelegramNativeMessage?
    @State private var copyToast: String?
    
    struct VideoTarget: Identifiable {
        let id = UUID()
        let url: URL
        let title: String
    }

    struct ImageTarget: Identifiable {
        let id = UUID()
        let urls: [URL]
        let startIndex: Int

        init(url: URL) {
            self.urls = [url]
            self.startIndex = 0
        }

        init(urls: [URL], startIndex: Int = 0) {
            self.urls = urls
            self.startIndex = min(max(0, startIndex), max(0, urls.count - 1))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if loadingDialogs && dialogs.isEmpty {
                ProgressView("正在同步 Telegram 订阅...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if subscribedDialogs.isEmpty {
                emptySubscribedView
            } else {
                mainContentView
            }
        }
        .navigationTitle(selectedDialog?.title ?? "Telegram 订阅")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    if let cfg = selectedDialog?.config {
                        currentConfig = cfg
                    }
                    showChannelFilterSheet = true
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "gearshape")
                        if let count = selectedDialog?.unreadCount, count > 0 {
                            Circle()
                                .fill(Color.blue)
                                .frame(width: 7, height: 7)
                                .offset(x: 3, y: -2)
                        }
                    }
                }
                .accessibilityLabel("频道设置")
            }
        }
        .overlay(alignment: .top) {
            if let copyToast {
                Text(copyToast)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.8), in: Capsule())
                    .padding(.top, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .fullScreenCover(item: $activeVideoTarget) { target in
            GestureVideoPlayerSheet(
                url: target.url,
                title: target.title,
                sourceLabel: "Telegram 原画"
            )
        }
        .sheet(item: $activeImageTarget) { target in
            TelegramZoomableImageViewer(urls: target.urls, startIndex: target.startIndex) {
                activeImageTarget = nil
            }
        }
        .sheet(item: $activeCommentsMsg) { msg in
            TelegramCommentsSheet(
                message: msg,
                onPlayVideo: { url, title in
                    activeCommentsMsg = nil
                    activeVideoTarget = VideoTarget(url: url, title: title)
                },
                onShowImage: { url in
                    activeCommentsMsg = nil
                    activeImageTarget = ImageTarget(url: url)
                },
                onToast: { t in
                    triggerToast(t)
                }
            )
        }
        .sheet(isPresented: $showAllDialogsSheet) {
            allDialogsManagementSheet
        }
        .sheet(isPresented: $showChannelFilterSheet) {
            channelFilterSheet
        }
        .sheet(item: $offlineCategoryRequest) { request in
            OfflineCategoryPickerSheet(
                title: request.isBatch ? "选择批量离线分类" : "选择离线分类",
                count: request.urls.count
            ) { option in
                Task {
                    if request.isBatch {
                        await submitOfflineBatch(urls: request.urls, category: option.rawValue)
                    } else if let url = request.urls.first {
                        await submitOffline(url: url, title: request.title, category: option.rawValue)
                    }
                }
            }
        }
        .task {
            await offlineStore.ensureLoaded(client: model.apiClient)
            await loadDialogsAndSubscriptions()
        }
    }

    // MARK: - 主内容区（频道水平胶囊栏 + 垂直消息流）

    private var mainContentView: some View {
        VStack(spacing: 0) {
            // 顶部横向频道切换栏
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(subscribedDialogs) { d in
                        let isSelected = selectedDialog?.id == d.id
                        Button {
                            selectedDialog = d
                            currentConfig = d.config ?? TelegramNativeChannelConfig()
                            Task { await loadMessages(chatId: d.id) }
                        } label: {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(isSelected ? Color.white : Color.accentColor)
                                    .frame(width: 8, height: 8)
                                Text(d.title)
                                    .font(.subheadline.weight(isSelected ? .bold : ((d.unreadCount ?? 0) > 0 ? .bold : .medium)))
                                    .lineLimit(1)
                                if let unread = d.unreadCount, unread > 0 {
                                    Text("\(unread)")
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(isSelected ? Color.white : Color.blue, in: Capsule())
                                        .foregroundStyle(isSelected ? Color.accentColor : Color.white)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(
                                isSelected ? Color.accentColor : Color(uiColor: .secondarySystemFill),
                                in: Capsule()
                            )
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .background(Color(uiColor: .systemBackground))
            .overlay(alignment: .bottom) {
                Divider()
            }

            // 内容视图区域（模式由当前已订阅频道配置决定，需调整可点右上角设置）
            if loadingMessages && messages.isEmpty {
                ProgressView("加载消息与资源...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                switch activeFeedMode {
                case .chat:
                    chatMessagesView
                case .videos:
                    videoStreamView
                case .downloads:
                    downloadsHubView
                }
            }
        }
    }

    // MARK: - 对话框模式视图

    private var chatMessagesView: some View {
        Group {
            if messages.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "tray")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text(hasMoreOlder ? "当前批次暂无匹配内容，可继续加载更早记录" : "当前频道暂无消息或均被过滤")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if hasMoreOlder {
                        Button {
                            Task { await loadOlderMessages() }
                        } label: {
                            HStack(spacing: 6) {
                                if loadingOlder {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.up.circle")
                                }
                                Text(loadingOlder ? "正在加载..." : "加载更早历史消息")
                            }
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                        }
                        .disabled(loadingOlder)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { scrollProxy in
                    ScrollView {
                        LazyVStack(spacing: 16) {
                            olderHistoryHeader(scrollProxy: scrollProxy)

                            ForEach(messages) { msg in
                                if msg.id == firstUnreadMsgId {
                                    unreadDividerView
                                        .id("UNREAD_DIVIDER_ANCHOR")
                                }
                                messageCard(msg)
                                    .id(msg.id)
                            }

                            // 底部锚点：保证最新的内容在最下方
                            Color.clear
                                .frame(height: 1)
                                .id("BOTTOM_MSG_ANCHOR")
                        }
                        .padding(16)
                    }
                    .refreshable {
                        if hasMoreOlder {
                            await loadOlderMessages(scrollProxy: scrollProxy)
                        } else {
                            triggerToast("已到最早的历史记录")
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        Button {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                                scrollProxy.scrollTo("BOTTOM_MSG_ANCHOR", anchor: .bottom)
                            }
                        } label: {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 34))
                                .foregroundStyle(Color.accentColor.opacity(0.85))
                                .background(Circle().fill(Color(uiColor: .systemBackground)))
                                .shadow(color: .black.opacity(0.18), radius: 4, x: 0, y: 2)
                        }
                        .padding(.trailing, 20)
                        .padding(.bottom, 16)
                    }
                    .onChange(of: initialAnchorVersion) { _, _ in
                        anchorToFirstUnreadOrBottom(proxy: scrollProxy, hasUnread: firstUnreadMsgId != nil)
                    }
                    .onAppear {
                        anchorToFirstUnreadOrBottom(proxy: scrollProxy, hasUnread: firstUnreadMsgId != nil)
                    }
                }
            }
        }
    }

    // MARK: - 消息卡片组件

    private func messageCard(_ msg: TelegramNativeMessage) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // 头部：发送者与时间
            HStack {
                if let d = selectedDialog {
                    Text(d.title)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if msg.isUnread == true {
                    Text("NEW 未读")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.18), in: Capsule())
                        .foregroundStyle(.blue)
                }
                if msg.isAlbum == true, let count = msg.albumCount {
                    Text("🎞️ 合集 \(count) 项")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.15), in: Capsule())
                        .foregroundStyle(.blue)
                }
                if let date = msg.date {
                    Text(formatDate(date))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            // 1. 合集媒体列表
            if msg.isAlbum == true, let mediaList = msg.mediaList, !mediaList.isEmpty {
                VStack(spacing: 8) {
                    ForEach(mediaList) { item in
                        if item.isVideo == true, let video = item.video {
                            videoPreviewRow(item.id, video: video)
                        } else if item.hasPhoto == true {
                            photoPreviewRow(item.id)
                        }
                    }
                }
            }
            // 2. 单独视频
            else if msg.isVideo == true, let video = msg.video {
                videoPreviewRow(msg.id, video: video)
            }
            // 3. 单独图片
            else if msg.hasPhoto == true {
                photoPreviewRow(msg.id)
            }

            // 正文描述
            if let text = msg.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(text)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(8)
            }

            // 离线下载资源盒子 (磁力/网盘/电驴 + 快速复制)
            if let links = msg.offlineLinks, !links.isEmpty {
                offlineLinksSection(links, parentText: msg.text)
            }

            // 评论区入口 (按需点击展开专属讨论抽屉)
            if let rCount = msg.repliesCount, rCount > 0 {
                Button {
                    activeCommentsMsg = msg
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "bubble.left.and.bubble.right.fill")
                            .font(.caption)
                        Text("\(rCount) 条评论")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(.blue)
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(msg.isUnread == true ? Color.blue.opacity(0.06) : Color(uiColor: .secondarySystemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(msg.isUnread == true ? Color.blue.opacity(0.4) : Color.clear, lineWidth: 1.5)
        )
    }

    // MARK: - 离线下载资源列表卡片
    private func offlineLinksSection(_ links: [TelegramNativeOfflineLink], parentText: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.purple)
                Text("离线下载资源 (\(links.count))")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.purple)
                Spacer()
                Text("快速导入 115 / 迅雷")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            ForEach(links) { lk in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(linkBadgeTitle(lk.type))
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(linkBadgeColor(lk.type).opacity(0.18), in: Capsule())
                            .foregroundStyle(linkBadgeColor(lk.type))

                        if lk.source == "comment" {
                            Text("评论区")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.blue.opacity(0.12), in: Capsule())
                                .foregroundStyle(.blue)
                        }

                        if let code = lk.code, !code.isEmpty {
                            Text("提取码: \(code)")
                                .font(.caption2.weight(.bold).monospaced())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.15), in: Capsule())
                                .foregroundStyle(.orange)
                        }
                        Spacer()
                    }

                    Text(lk.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)

                    Text(lk.url)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    HStack(spacing: 8) {
                        if OfflineHistoryStore.canSubmitOffline(lk.url, linkType: lk.type) {
                            let isOff = offlineStore.isOfflined(lk.url)
                            Button {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                offlineCategoryRequest = TelegramOfflineCategoryRequest(
                                    urls: [lk.url],
                                    title: lk.name,
                                    isBatch: false
                                )
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: isOff ? "checkmark.icloud.fill" : "icloud.and.arrow.down")
                                    Text(isOff ? "已离线" : "离线")
                                }
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(isOff ? Color.green : Color.purple, in: Capsule())
                                .foregroundStyle(.white)
                            }
                            .disabled(!offlineStore.busyKey.isEmpty)
                        }

                        Button {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            let clean = lk.textWithoutLinks ?? removeURLsFromText(parentText ?? lk.name)
                            let finalText = (lk.code != nil && !clean.contains(lk.code!)) ? "\(clean)\n提取码: \(lk.code!)" : clean
                            UIPasteboard.general.string = finalText
                            triggerToast("📄 已复制信息文本（无链接）")
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "doc.text")
                                Text("复制文本")
                            }
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.blue, in: Capsule())
                            .foregroundStyle(.white)
                        }

                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            let isDirect = lk.url.hasPrefix("magnet:") || lk.url.hasPrefix("ed2k:") || lk.url.hasPrefix("thunder:")
                            let linkStr = (!isDirect && lk.code != nil) ? "\(lk.url) 提取码: \(lk.code!)" : lk.url
                            UIPasteboard.general.string = linkStr
                            triggerToast("🔗 已复制下载链接")
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "link")
                                Text("复制链接")
                            }
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                            .foregroundStyle(.primary)
                        }
                    }
                    .padding(.top, 2)
                }
                .padding(10)
                .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(12)
        .background(Color.purple.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }

    // 视频卡片行（点击直调 GestureVideoPlayerSheet）
    private func videoPreviewRow(_ msgId: Int64, video: TelegramNativeVideo) -> some View {
        Button {
            guard let chatId = selectedDialog?.id,
                  let streamURL = model.apiClient?.telegramUserStreamURL(chatId: chatId, messageId: msgId) else {
                return
            }
            activeVideoTarget = VideoTarget(url: streamURL, title: video.fileName ?? "Telegram 视频")
        } label: {
            ZStack {
                Color.black.opacity(0.85)
                    .frame(height: 180)
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                // 尝试加载缩略图
                if let chatId = selectedDialog?.id,
                   let thumbURL = model.apiClient?.telegramUserThumbURL(chatId: chatId, messageId: msgId) {
                    AsyncImage(url: thumbURL) { phase in
                        if let img = phase.image {
                            img.resizable()
                                .scaledToFill()
                                .frame(height: 180)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                    }
                }

                // 播放遮罩与按钮
                Circle()
                    .fill(.ultraThinMaterial)
                    .frame(width: 54, height: 54)
                Image(systemName: "play.fill")
                    .font(.title2)
                    .foregroundStyle(.white)

                // 底部信息条
                VStack {
                    Spacer()
                    HStack {
                        if let name = video.fileName {
                            Text(name)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                        }
                        Spacer()
                        if let dur = video.duration {
                            Text(formatDuration(dur))
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.black.opacity(0.6), in: Capsule())
                        }
                        if let size = video.fileSize {
                            Text(formatFileSize(size))
                                .font(.caption2)
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(8)
                    .background(.linearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom))
                }
            }
        }
        .buttonStyle(.plain)
    }

    // 图片卡片行
    private func photoPreviewRow(_ msgId: Int64) -> some View {
        Button {
            guard let chatId = selectedDialog?.id,
                  let thumbURL = model.apiClient?.telegramUserThumbURL(chatId: chatId, messageId: msgId) else {
                return
            }
            activeImageTarget = ImageTarget(url: thumbURL)
        } label: {
            if let chatId = selectedDialog?.id,
               let thumbURL = model.apiClient?.telegramUserThumbURL(chatId: chatId, messageId: msgId) {
                AsyncImage(url: thumbURL) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable()
                            .scaledToFit()
                            .frame(maxHeight: 240)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    case .failure:
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.gray.opacity(0.3))
                            .frame(height: 120)
                            .overlay(Image(systemName: "photo"))
                    default:
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.gray.opacity(0.2))
                            .frame(height: 120)
                            .overlay(ProgressView())
                    }
                }
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - 无订阅空状态

    private var emptySubscribedView: some View {
        VStack(spacing: 16) {
            Image(systemName: "star.slash.fill")
                .font(.system(size: 52))
                .foregroundStyle(.orange)
            Text("暂无订阅的频道")
                .font(.title2.weight(.bold))
            Text("您可以在 Web 端或点击下方按钮，将您常看的频道/群组添加至订阅列表，这里将专为您呈现纯净视频流。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button {
                showAllDialogsSheet = true
            } label: {
                Label("从全部对话中订阅", systemImage: "star.fill")
                    .font(.headline)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .background(Color.accentColor, in: Capsule())
                    .foregroundStyle(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    // MARK: - 频道订阅管理弹窗（订阅时直接指定模式，未订阅频道不在主列表显示）

    private var allDialogsManagementSheet: some View {
        NavigationStack {
            List {
                Section("订阅频道并选择内容模式（未订阅频道不在主列表显示）") {
                    ForEach(dialogs) { d in
                        let currentMode = pendingSubModes[d.id] ?? d.config?.mode ?? "chat"
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(d.title)
                                        .font(.headline)
                                        .lineLimit(1)
                                    if let user = d.username, !user.isEmpty {
                                        Text("@\(user)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Button {
                                    Task { await toggleSub(d, mode: currentMode) }
                                } label: {
                                    Text((d.isSubscribed == true) ? "已订阅" : "订阅")
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background((d.isSubscribed == true) ? Color.orange.opacity(0.16) : Color.accentColor, in: Capsule())
                                        .foregroundStyle((d.isSubscribed == true) ? Color.orange : Color.white)
                                }
                                .buttonStyle(.borderless)
                            }

                            HStack(spacing: 6) {
                                Text("模式:")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                ForEach(TelegramFeedMode.allCases) { mode in
                                    let active = currentMode == mode.rawValue
                                    Button {
                                        pendingSubModes[d.id] = mode.rawValue
                                        if d.isSubscribed == true {
                                            Task { await updateDialogModeQuick(d, mode: mode.rawValue) }
                                        }
                                    } label: {
                                        Text(mode.shortTitle)
                                            .font(.caption2.weight(active ? .bold : .regular))
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 4)
                                            .background(active ? Color.accentColor : Color(uiColor: .secondarySystemFill), in: Capsule())
                                            .foregroundStyle(active ? Color.white : Color.primary)
                                    }
                                    .buttonStyle(.borderless)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("管理订阅频道")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showAllDialogsSheet = false }
                }
            }
        }
    }

    // MARK: - 频道订阅与过滤配置 Sheet
    private var channelFilterSheet: some View {
        NavigationStack {
            Form {
                if let d = selectedDialog {
                    Section {
                        HStack(spacing: 12) {
                            Circle()
                                .fill(Color.accentColor.opacity(0.18))
                                .frame(width: 44, height: 44)
                                .overlay {
                                    Text(String(d.title.prefix(1)).uppercased())
                                        .font(.headline.weight(.bold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(d.title)
                                    .font(.headline)
                                Text("ID: \(d.id) · \(d.isChannel == true ? "频道" : "群组")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section("快捷操作") {
                    if let d = selectedDialog {
                        Button {
                            showChannelFilterSheet = false
                            Task { await markSelectedDialogAsRead() }
                        } label: {
                            Label(
                                (d.unreadCount ?? 0) > 0 ? "一键标为已读 (\(d.unreadCount ?? 0))" : "标为已读",
                                systemImage: "checkmark.circle"
                            )
                        }

                        Button {
                            showChannelFilterSheet = false
                            Task { await loadMessages(chatId: d.id) }
                        } label: {
                            Label("刷新最新消息", systemImage: "arrow.clockwise")
                        }
                    }

                    Button {
                        showChannelFilterSheet = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            showAllDialogsSheet = true
                        }
                    } label: {
                        Label("管理订阅频道", systemImage: "list.star")
                    }
                }

                Section("频道内容模式（低频调整）") {
                    Picker("浏览模式", selection: $currentConfig.mode) {
                        ForEach(TelegramFeedMode.allCases) { mode in
                            Text(mode.title).tag(mode.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text("下载区会自动过滤视频封面，仅展示图片、可复制标题与下载链接。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Section("显示内容类型 (至少勾选一项)") {
                    Toggle(isOn: $currentConfig.showVideos) {
                        Label("🎬 视频 (Videos)", systemImage: "video.fill")
                    }
                    Toggle(isOn: $currentConfig.showPhotos) {
                        Label("📷 图片 (Photos)", systemImage: "photo.fill")
                    }
                    Toggle(isOn: $currentConfig.showLinks) {
                        Label("🧲 离线下载链接 (Offline Links)", systemImage: "arrow.down.circle.fill")
                    }
                }

                Section("高级识别与过滤引擎") {
                    Toggle(isOn: $currentConfig.penetrateComments) {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("💬 开启评论区识别", systemImage: "bubble.left.and.bubble.right.fill")
                            Text("自动穿透抓取评论区里的视频、图片和离线下载链接")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle(isOn: $currentConfig.filterAds) {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("🛡️ 智能防广告过滤", systemImage: "shield.fill")
                            Text("自动过滤博彩、洗钱、黑产等垃圾广告")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle(isOn: $currentConfig.filterDuplicates) {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("♻️ 智能防刷屏消重", systemImage: "arrow.2.squarepath")
                            Text("基于文本指纹与媒体哈希折叠重复推送")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("订阅过滤设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") {
                        showChannelFilterSheet = false
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存并应用") {
                        Task {
                            await saveChannelConfig()
                        }
                    }
                    .bold()
                }
            }
        }
    }

    // MARK: - 数据请求与操作

    private func saveChannelConfig() async {
        guard let d = selectedDialog, let client = model.apiClient else { return }
        do {
            let updated = try await client.telegramUpdateSubscriptionConfig(chatId: d.id, config: currentConfig)
            if let idx = dialogs.firstIndex(where: { $0.id == d.id }) {
                dialogs[idx].config = updated
            }
            if let idx = subscribedDialogs.firstIndex(where: { $0.id == d.id }) {
                subscribedDialogs[idx].config = updated
            }
            selectedDialog?.config = updated
            showChannelFilterSheet = false
            triggerToast("✅ 频道过滤设置已更新")
            await loadMessages(chatId: d.id)
        } catch {
            triggerToast("保存失败: \(error.localizedDescription)")
        }
    }

    private func loadDialogsAndSubscriptions() async {
        guard let client = model.apiClient else { return }
        loadingDialogs = true
        do {
            let res = try await client.telegramUserDialogs()
            dialogs = res.dialogs
            subscribedDialogs = res.dialogs.filter { $0.isSubscribed == true }
            if selectedDialog == nil, let first = subscribedDialogs.first {
                selectedDialog = first
                currentConfig = first.config ?? TelegramNativeChannelConfig()
                await loadMessages(chatId: first.id)
            }
        } catch {
            errorText = error.localizedDescription
        }
        loadingDialogs = false
    }

    private var firstUnreadMsgId: Int64? {
        // messages 为时间正序 [较早 -> 最新]，找到第一条未读消息 ID
        messages.first(where: { $0.isUnread == true })?.id
    }

    private var unreadDividerView: some View {
        HStack(spacing: 8) {
            Rectangle()
                .fill(Color.blue.opacity(0.35))
                .frame(height: 1)
            HStack(spacing: 4) {
                Image(systemName: "bookmark.fill")
                    .font(.system(size: 10))
                Text("上次看到这里 · 以下为未读新消息")
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(Color.blue)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.blue.opacity(0.12), in: Capsule())
            Rectangle()
                .fill(Color.blue.opacity(0.35))
                .frame(height: 1)
        }
        .padding(.vertical, 6)
    }

    private var currentModeOldestVisibleId: Int64? {
        switch activeFeedMode {
        case .videos: return videoMessages.first?.id
        case .downloads: return downloadableMessages.first?.id
        case .chat: return messages.first?.id
        }
    }

    @ViewBuilder
    private func olderHistoryHeader(scrollProxy: ScrollViewProxy) -> some View {
        if loadingOlder {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在加载更早历史消息...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)
        } else if hasMoreOlder {
            Button {
                Task { await loadOlderMessages(scrollProxy: scrollProxy) }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.circle")
                    Text("加载更早历史消息")
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.vertical, 6)
                .padding(.horizontal, 14)
                .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
            }
            .padding(.top, 4)
        } else if !messages.isEmpty {
            Text("已到最早的历史记录")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .padding(.vertical, 6)
        }
    }

    private func loadMessages(chatId: Int64) async {
        guard let client = model.apiClient else { return }
        loadingMessages = true
        messages = []
        hasMoreOlder = true
        nextHistoricalOffsetId = 0
        do {
            let page = try await client.telegramUserMessages(
                chatId: chatId,
                offsetId: 0,
                limit: 50,
                filterAds: currentConfig.filterAds,
                filterDuplicates: currentConfig.filterDuplicates,
                config: currentConfig
            )
            guard selectedDialog?.id == chatId else { return }
            // Telegram API 默认返回从新到旧，统一按消息 ID 升序排列 [较早 -> 最新]
            messages = page.messages.sorted { $0.id < $1.id }
            nextHistoricalOffsetId = page.nextOffsetId
            hasMoreOlder = page.hasMore && page.nextOffsetId > 1
            initialAnchorVersion += 1
        } catch {
            if selectedDialog?.id == chatId {
                errorText = error.localizedDescription
            }
        }
        loadingMessages = false
    }

    /// 进入频道后单次精准定位到「第一条未读」或最底部，避免画面上下乱跳。
    private func anchorToFirstUnreadOrBottom(proxy: ScrollViewProxy, hasUnread: Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            if hasUnread {
                proxy.scrollTo("UNREAD_DIVIDER_ANCHOR", anchor: .top)
            } else {
                proxy.scrollTo("BOTTOM_MSG_ANCHOR", anchor: .bottom)
            }
        }
    }

    private func loadOlderMessages(scrollProxy: ScrollViewProxy? = nil) async {
        guard let d = selectedDialog, let client = model.apiClient, !loadingOlder, hasMoreOlder else { return }
        let reqDialogId = d.id
        let anchorId = currentModeOldestVisibleId
        loadingOlder = true
        defer { loadingOlder = false }

        do {
            for _ in 0..<3 {
                guard hasMoreOlder else { break }
                let cursorId = nextHistoricalOffsetId > 0 ? nextHistoricalOffsetId : (messages.map(\.id).min() ?? 0)
                if cursorId <= 1 {
                    hasMoreOlder = false
                    break
                }

                let page = try await client.telegramUserMessages(
                    chatId: reqDialogId,
                    offsetId: cursorId,
                    limit: 50,
                    filterAds: currentConfig.filterAds,
                    filterDuplicates: currentConfig.filterDuplicates,
                    config: currentConfig
                )
                guard selectedDialog?.id == reqDialogId else { return }

                let cursorMoved = page.nextOffsetId > 0 && page.nextOffsetId < cursorId
                if cursorMoved {
                    nextHistoricalOffsetId = page.nextOffsetId
                } else {
                    hasMoreOlder = false
                }
                hasMoreOlder = cursorMoved && page.hasMore && nextHistoricalOffsetId > 1

                let existingIds = Set(messages.map(\.id))
                let newUnique = page.messages.filter { !existingIds.contains($0.id) }
                if !newUnique.isEmpty {
                    messages = (newUnique + messages).sorted { $0.id < $1.id }
                    if let anchorId, let scrollProxy {
                        DispatchQueue.main.async {
                            scrollProxy.scrollTo(anchorId, anchor: .top)
                        }
                    }
                    break
                }
                if !hasMoreOlder {
                    break
                }
            }
        } catch {
            if selectedDialog?.id == reqDialogId {
                triggerToast("加载更早消息失败：\(error.localizedDescription)")
            }
        }
    }

    private func linkBadgeTitle(_ type: String) -> String {
        switch type {
        case "magnet": return "🧲 磁力链"
        case "115": return "📦 115网盘"
        case "quark": return "⚡ 夸克网盘"
        case "baidu": return "☁️ 百度网盘"
        case "pikpak": return "🚀 PikPak"
        case "ed2k": return "🐴 ED2K电驴"
        case "thunder": return "⚡ 迅雷下载"
        case "aliyun": return "📂 阿里云盘"
        case "uc": return "🛸 UC网盘"
        case "xunlei": return "🌩️ 迅雷云盘"
        default: return "🔗 离线下载"
        }
    }

    private func linkBadgeColor(_ type: String) -> Color {
        switch type {
        case "magnet": return .orange
        case "115": return .red
        case "quark": return .green
        case "baidu": return .blue
        case "pikpak": return .purple
        case "ed2k": return .brown
        case "thunder": return .yellow
        default: return .indigo
        }
    }

    private func toggleSub(_ dialog: TelegramNativeDialog, mode: String? = nil) async {
        guard let client = model.apiClient else { return }
        do {
            let result = try await client.telegramToggleSubscription(chatId: dialog.id, mode: mode)
            if let idx = dialogs.firstIndex(where: { $0.id == dialog.id }) {
                dialogs[idx].isSubscribed = result.isSubscribed
                if let cfg = result.config {
                    dialogs[idx].config = cfg
                }
            }
            subscribedDialogs = dialogs.filter { $0.isSubscribed == true }
            if result.isSubscribed {
                let mTitle = (TelegramFeedMode(rawValue: result.config?.mode ?? mode ?? "chat") ?? .chat).title
                triggerToast("已订阅 \(dialog.title)（\(mTitle)）")
                if selectedDialog == nil {
                    if let updated = subscribedDialogs.first(where: { $0.id == dialog.id }) {
                        selectedDialog = updated
                        currentConfig = updated.config ?? TelegramNativeChannelConfig()
                        await loadMessages(chatId: updated.id)
                    }
                }
            } else {
                triggerToast("已取消订阅")
                if selectedDialog?.id == dialog.id {
                    selectedDialog = subscribedDialogs.first
                    if let next = selectedDialog {
                        currentConfig = next.config ?? TelegramNativeChannelConfig()
                        await loadMessages(chatId: next.id)
                    } else {
                        messages = []
                    }
                }
            }
        } catch {
            triggerToast("操作失败: \(error.localizedDescription)")
        }
    }

    private func updateDialogModeQuick(_ dialog: TelegramNativeDialog, mode: String) async {
        guard let client = model.apiClient else { return }
        var cfg = dialog.config ?? TelegramNativeChannelConfig()
        cfg.mode = mode
        do {
            let updated = try await client.telegramUpdateSubscriptionConfig(chatId: dialog.id, config: cfg)
            if let idx = dialogs.firstIndex(where: { $0.id == dialog.id }) {
                dialogs[idx].config = updated
            }
            subscribedDialogs = dialogs.filter { $0.isSubscribed == true }
            if selectedDialog?.id == dialog.id {
                selectedDialog?.config = updated
                currentConfig = updated
                await loadMessages(chatId: dialog.id)
            }
            let mTitle = (TelegramFeedMode(rawValue: mode) ?? .chat).title
            triggerToast("已将「\(dialog.title)」设为\(mTitle)模式")
        } catch {
            triggerToast("更新模式失败: \(error.localizedDescription)")
        }
    }

    private func markSelectedDialogAsRead() async {
        guard let d = selectedDialog, let client = model.apiClient else { return }
        do {
            try await client.telegramUserMarkRead(chatId: d.id)
            if let idx = dialogs.firstIndex(where: { $0.id == d.id }) {
                dialogs[idx].unreadCount = 0
            }
            if let idx = subscribedDialogs.firstIndex(where: { $0.id == d.id }) {
                subscribedDialogs[idx].unreadCount = 0
            }
            selectedDialog?.unreadCount = 0
            for idx in messages.indices {
                messages[idx].isUnread = false
            }
            triggerToast("✅ 已一键标记已读")
        } catch {
            triggerToast("标记已读失败: \(error.localizedDescription)")
        }
    }

    private func triggerToast(_ text: String) {
        withAnimation { copyToast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            withAnimation { copyToast = nil }
        }
    }

    private func formatDate(_ dateStr: String) -> String {
        return dateStr.replacingOccurrences(of: "-", with: "/")
    }

    private func formatDuration(_ sec: Double) -> String {
        let m = Int(sec) / 60
        let s = Int(sec) % 60
        return String(format: "%02d:%02d", m, s)
    }

    private func formatFileSize(_ bytes: Int64) -> String {
        if bytes < 1024 * 1024 {
            return String(format: "%.1f KB", Double(bytes) / 1024.0)
        } else if bytes < 1024 * 1024 * 1024 {
            return String(format: "%.1f MB", Double(bytes) / (1024.0 * 1024.0))
        } else {
            return String(format: "%.2f GB", Double(bytes) / (1024.0 * 1024.0 * 1024.0))
        }
    }

    private func removeURLsFromText(_ text: String) -> String {
        var t = text
        // 1. 解开 Markdown 链接 [标签](链接) -> 标签
        t = t.replacingOccurrences(of: #"\x5B([^\x5D\r\n]+)\x5D\([^\)\r\n]+\)"#, with: "$1", options: .regularExpression)
        // 2. 剥离 Markdown 格式装饰字符
        t = t.replacingOccurrences(of: #"[`\*_~]"#, with: "", options: .regularExpression)
        // 3. 剥离网络与离线协议链接
        t = t.replacingOccurrences(of: "https?://\\S+", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "magnet:\\?\\S+", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "ed2k://\\S+", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "thunder://\\S+", with: "", options: .regularExpression)
        let lines = t.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { line in
                guard !line.isEmpty else { return false }
                let isPrefixOnly = line.range(of: #"^(?:网盘|链接|下载地址|转存|下载|夸克|115|百度|迅雷|阿里)[:：\s]*$"#, options: .regularExpression) != nil
                return !isPrefixOnly
            }
        let res = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return res.isEmpty ? text : res
    }
    // MARK: - 模式 2: 视频流视图与卡片

    private var videoMessages: [TelegramNativeMessage] {
        messages.filter { $0.isVideo == true || $0.video != nil || ($0.mediaList?.contains(where: { $0.isVideo == true }) ?? false) }
    }

    private var firstUnreadVideoMsgId: Int64? {
        videoMessages.first(where: { $0.isUnread == true })?.id
    }

    private var videoStreamView: some View {
        VStack(spacing: 0) {
            if videoMessages.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "video.slash")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text(hasMoreOlder ? "当前批次暂无匹配内容，可继续加载更早记录" : "当前频道暂无视频内容")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if hasMoreOlder {
                        Button {
                            Task { await loadOlderMessages() }
                        } label: {
                            HStack(spacing: 6) {
                                if loadingOlder {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.up.circle")
                                }
                                Text(loadingOlder ? "正在加载..." : "加载更早历史消息")
                            }
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                        }
                        .disabled(loadingOlder)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { scrollProxy in
                    ScrollView {
                        LazyVStack(spacing: 14) {
                            olderHistoryHeader(scrollProxy: scrollProxy)

                            ForEach(videoMessages) { msg in
                                if msg.id == firstUnreadVideoMsgId {
                                    unreadDividerView
                                        .id("UNREAD_DIVIDER_ANCHOR")
                                }
                                videoStreamCard(msg)
                                    .id(msg.id)
                            }
                            Color.clear
                                .frame(height: 1)
                                .id("BOTTOM_MSG_ANCHOR")
                        }
                        .padding(16)
                    }
                    .refreshable {
                        if hasMoreOlder {
                            await loadOlderMessages(scrollProxy: scrollProxy)
                        } else {
                            triggerToast("已到最早的历史记录")
                        }
                    }
                    .onChange(of: initialAnchorVersion) { _, _ in
                        anchorToFirstUnreadOrBottom(proxy: scrollProxy, hasUnread: firstUnreadVideoMsgId != nil)
                    }
                    .onAppear {
                        anchorToFirstUnreadOrBottom(proxy: scrollProxy, hasUnread: firstUnreadVideoMsgId != nil)
                    }
                }
            }
        }
    }

    private func videoStreamCard(_ msg: TelegramNativeMessage) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if msg.isUnread == true {
                    Circle()
                        .fill(Color.blue)
                        .frame(width: 8, height: 8)
                }
                Text(getMessageFirstLine(msg.text))
                    .font(.subheadline.bold())
                    .lineLimit(1)
                Spacer()
                if msg.isUnread == true {
                    Text("未读")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.15), in: Capsule())
                        .foregroundStyle(.blue)
                }
                if let d = msg.date {
                    Text(formatDate(d))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            // 视频缩略图与快速点击播放
            if let chatId = selectedDialog?.id,
               let streamURL = model.apiClient?.telegramUserStreamURL(chatId: chatId, messageId: msg.id) {
                let thumbURL = model.apiClient?.telegramUserThumbURL(chatId: chatId, messageId: msg.id)
                Button {
                    activeVideoTarget = VideoTarget(url: streamURL, title: msg.video?.fileName ?? getMessageFirstLine(msg.text))
                } label: {
                    ZStack {
                        Color.black
                        if let thumbURL {
                            AsyncImage(url: thumbURL) { phase in
                                if let img = phase.image {
                                    img.resizable().scaledToFit()
                                }
                            }
                        }
                        Circle()
                            .fill(.black.opacity(0.6))
                            .frame(width: 48, height: 48)
                            .overlay(Image(systemName: "play.fill").font(.title3).foregroundStyle(.white))
                    }
                    .frame(height: 190)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)

                HStack {
                    if let size = msg.video?.fileSize {
                        Text(formatFileSize(size))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if let dur = msg.video?.duration {
                        Text("⏱ \(formatDuration(Double(dur)))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        UIPasteboard.general.string = streamURL.absoluteString
                        triggerToast("已复制视频原画直链")
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.on.doc")
                            Text("复制直链")
                        }
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                    }
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color(uiColor: .separator).opacity(0.4), lineWidth: 0.8)
        )
    }

    // MARK: - 模式 3: 下载区专区视图与卡片

    private var downloadableMessages: [TelegramNativeMessage] {
        messages.filter { !extractOfflineLinks(from: $0).isEmpty }
    }

    private func isLinkCopied(_ url: String) -> Bool {
        copiedLinksStore.contains(url)
    }

    private func markLinkCopied(_ url: String) {
        copiedLinksStore.insert(url)
        UserDefaults.standard.set(Array(copiedLinksStore), forKey: "pml_tg_copied_links")
    }

    private func copySingleLink(_ url: String) {
        UIPasteboard.general.string = url
        markLinkCopied(url)
        triggerToast("已复制下载链接")
    }

    private func toggleSelectDownloadMsg(_ id: Int64) {
        if selectedDownloadMsgIds.contains(id) {
            selectedDownloadMsgIds.remove(id)
        } else {
            selectedDownloadMsgIds.insert(id)
        }
    }

    private func toggleSelectAllDownloads() {
        if selectedDownloadMsgIds.count >= downloadableMessages.count {
            selectedDownloadMsgIds.removeAll()
        } else {
            selectedDownloadMsgIds = Set(downloadableMessages.map { $0.id })
        }
    }

    private func batchCopySelectedLinks() {
        guard !selectedDownloadMsgIds.isEmpty else {
            triggerToast("请先勾选需要复制的资源项")
            return
        }
        var urlsToCopy: [String] = []
        for msg in downloadableMessages {
            if selectedDownloadMsgIds.contains(msg.id) {
                let lks = extractOfflineLinks(from: msg)
                for lk in lks {
                    if !lk.url.isEmpty {
                        urlsToCopy.append(lk.url)
                        markLinkCopied(lk.url)
                    }
                }
            }
        }
        guard !urlsToCopy.isEmpty else {
            triggerToast("所选项未找到有效下载链接")
            return
        }
        UIPasteboard.general.string = urlsToCopy.joined(separator: "\n")
        triggerToast("✓ 已批量多行复制 \(urlsToCopy.count) 条下载链接")
    }

    private func requestBatchOfflineCategory() {
        guard !selectedDownloadMsgIds.isEmpty else {
            triggerToast("请先勾选需要投送离线的资源项")
            return
        }
        let urls = downloadableMessages
            .filter { selectedDownloadMsgIds.contains($0.id) }
            .flatMap { extractOfflineLinks(from: $0) }
            .filter { OfflineHistoryStore.canSubmitOffline($0.url, linkType: $0.type) }
            .map { $0.url }
        guard !urls.isEmpty else {
            triggerToast("所选项中无可离线链接（如 magnet/ed2k/thunder）")
            return
        }
        offlineCategoryRequest = TelegramOfflineCategoryRequest(urls: urls, title: nil, isBatch: true)
    }

    private func submitOffline(url: String, title: String?, category: String) async {
        guard let client = model.apiClient else { return }
        do {
            let task = try await offlineStore.submit(
                client: client,
                magnet: url,
                title: title,
                category: category
            )
            triggerToast("☁️ 已提交离线：" + task.targetDir)
        } catch {
            triggerToast("❌ 离线失败：" + error.localizedDescription)
        }
    }

    private func submitOfflineBatch(urls: [String], category: String) async {
        guard let client = model.apiClient else { return }
        do {
            let summary = try await offlineStore.submitBatch(
                client: client,
                rawUrls: urls,
                category: category
            )
            if summary.succeeded > 0 {
                let failure = summary.failed > 0 ? "，失败 " + String(summary.failed) + " 条" : ""
                triggerToast("☁️ 批量离线：成功 " + String(summary.succeeded) + " 条，跳过 " + String(summary.skipped) + " 条" + failure)
            } else if summary.skipped > 0 && summary.failed == 0 {
                triggerToast("✅ 所选链接均已离线过")
            } else {
                triggerToast("❌ 批量离线失败 " + String(summary.failed) + " 条")
            }
        } catch {
            triggerToast("❌ 批量离线失败：" + error.localizedDescription)
        }
    }
    private func getMessageFirstLine(_ text: String?) -> String {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return "未命名资源"
        }
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let first = lines.first else { return "未命名资源" }
        var cleaned = first
        while cleaned.hasPrefix("#") || cleaned.hasPrefix("*") || cleaned.hasPrefix("-") || cleaned.hasPrefix("•") || cleaned.hasPrefix(">") || cleaned.hasPrefix(" ") {
            cleaned.removeFirst()
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? first : cleaned
    }

    private func extractOfflineLinks(from msg: TelegramNativeMessage) -> [TelegramNativeOfflineLink] {
        if let links = msg.offlineLinks, !links.isEmpty {
            return links
        }
        guard let text = msg.text else { return [] }
        var result: [TelegramNativeOfflineLink] = []
        let magnetPattern = #"magnet:\?xt=urn:btih:[a-zA-Z0-9]{32,40}[^\s]*"#
        if let regex = try? NSRegularExpression(pattern: magnetPattern, options: .caseInsensitive) {
            let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: text.utf16.count))
            for m in matches {
                if let r = Range(m.range, in: text) {
                    let url = String(text[r])
                    result.append(TelegramNativeOfflineLink(name: "磁力链接", url: url, code: nil, type: "magnet", copyText: url, textWithoutLinks: nil, source: "message"))
                }
            }
        }
        let ed2kPattern = #"ed2k://[^\s]+"#
        if let regex = try? NSRegularExpression(pattern: ed2kPattern, options: .caseInsensitive) {
            let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: text.utf16.count))
            for m in matches {
                if let r = Range(m.range, in: text) {
                    let url = String(text[r])
                    result.append(TelegramNativeOfflineLink(name: "电驴链接", url: url, code: nil, type: "ed2k", copyText: url, textWithoutLinks: nil, source: "message"))
                }
            }
        }
        return result
    }

    private var firstUnreadDownloadMsgId: Int64? {
        downloadableMessages.first(where: { $0.isUnread == true })?.id
    }

    /// 下载区只抓图片，自动过滤视频（不抓取、不显示视频封面）。
    private func downloadPhotoURLs(for msg: TelegramNativeMessage) -> [URL] {
        guard let chatId = selectedDialog?.id, let client = model.apiClient else { return [] }
        var result: [URL] = []
        if let list = msg.mediaList, !list.isEmpty {
            for item in list where item.hasPhoto == true && item.isVideo != true {
                if let u = client.telegramUserThumbURL(chatId: chatId, messageId: item.id) {
                    result.append(u)
                }
            }
        }
        if result.isEmpty && msg.hasPhoto == true && msg.isVideo != true {
            if let u = client.telegramUserThumbURL(chatId: chatId, messageId: msg.id) {
                result.append(u)
            }
        }
        return result
    }

    private var downloadsHubView: some View {
        VStack(spacing: 0) {
            // 顶部批量操作栏
            HStack {
                Button {
                    toggleSelectAllDownloads()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: selectedDownloadMsgIds.count > 0 && selectedDownloadMsgIds.count >= downloadableMessages.count ? "checkmark.circle.fill" : (selectedDownloadMsgIds.count > 0 ? "minus.circle.fill" : "circle"))
                            .foregroundStyle(Color.accentColor)
                        Text("全选 (\(downloadableMessages.count))")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                    }
                }

                Spacer()

                Text("已选 \(selectedDownloadMsgIds.count) 项")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color(uiColor: .secondarySystemBackground), in: Capsule())

                Button {
                    requestBatchOfflineCategory()
                } label: {
                    HStack(spacing: 4) {
                        if offlineStore.batchBusy {
                            ProgressView().controlSize(.mini).tint(.white)
                        } else {
                            Image(systemName: "icloud.and.arrow.down.fill")
                        }
                        Text(offlineStore.batchBusy ? "投送中" : "批量离线")
                    }
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background((selectedDownloadMsgIds.isEmpty || offlineStore.batchBusy) ? Color.gray.opacity(0.5) : Color.purple, in: Capsule())
                }
                .disabled(selectedDownloadMsgIds.isEmpty || offlineStore.batchBusy)

                Button {
                    batchCopySelectedLinks()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.on.doc.fill")
                        Text("批量复制")
                    }
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(selectedDownloadMsgIds.isEmpty ? Color.gray.opacity(0.5) : Color.green, in: Capsule())
                }
                .disabled(selectedDownloadMsgIds.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color(uiColor: .systemBackground))
            .overlay(alignment: .bottom) {
                Divider()
            }

            if downloadableMessages.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "arrow.down.doc")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text(hasMoreOlder ? "当前批次暂无匹配内容，可继续加载更早记录" : "当前频道暂无可下载资源")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if hasMoreOlder {
                        Button {
                            Task { await loadOlderMessages() }
                        } label: {
                            HStack(spacing: 6) {
                                if loadingOlder {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.up.circle")
                                }
                                Text(loadingOlder ? "正在加载..." : "加载更早历史消息")
                            }
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                        }
                        .disabled(loadingOlder)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { scrollProxy in
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            olderHistoryHeader(scrollProxy: scrollProxy)

                            ForEach(downloadableMessages) { msg in
                                if msg.id == firstUnreadDownloadMsgId {
                                    unreadDividerView
                                        .id("UNREAD_DIVIDER_ANCHOR")
                                }
                                downloadCard(msg)
                                    .id(msg.id)
                            }
                            Color.clear
                                .frame(height: 1)
                                .id("BOTTOM_MSG_ANCHOR")
                        }
                        .padding(16)
                    }
                    .refreshable {
                        if hasMoreOlder {
                            await loadOlderMessages(scrollProxy: scrollProxy)
                        } else {
                            triggerToast("已到最早的历史记录")
                        }
                    }
                    .onChange(of: initialAnchorVersion) { _, _ in
                        anchorToFirstUnreadOrBottom(proxy: scrollProxy, hasUnread: firstUnreadDownloadMsgId != nil)
                    }
                    .onAppear {
                        anchorToFirstUnreadOrBottom(proxy: scrollProxy, hasUnread: firstUnreadDownloadMsgId != nil)
                    }
                }
            }
        }
    }

    private func downloadCard(_ msg: TelegramNativeMessage) -> some View {
        let isSelected = selectedDownloadMsgIds.contains(msg.id)
        let links = extractOfflineLinks(from: msg)
        let photoURLs = downloadPhotoURLs(for: msg)
        let firstLineTitle = getMessageFirstLine(msg.text)
        return HStack(alignment: .top, spacing: 12) {
            // 选择复选框
            Button {
                toggleSelectDownloadMsg(msg.id)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            .padding(.top, 4)

            VStack(alignment: .leading, spacing: 10) {
                // 1. 文字标题：支持选中复制 + 一键复制标题按钮 + 未读标记
                HStack(alignment: .center, spacing: 6) {
                    if msg.isUnread == true {
                        Circle()
                            .fill(Color.blue)
                            .frame(width: 8, height: 8)
                    }
                    Text(firstLineTitle)
                        .font(.subheadline.bold())
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                    Spacer(minLength: 4)
                    Button {
                        UIPasteboard.general.string = firstLineTitle
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        triggerToast("已复制标题")
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 10))
                            Text("复制标题")
                                .font(.caption2.weight(.semibold))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color(uiColor: .secondarySystemFill), in: Capsule())
                        .foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)
                }

                if let d = msg.date {
                    HStack(spacing: 6) {
                        if msg.isUnread == true {
                            Text("未读")
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.blue.opacity(0.15), in: Capsule())
                                .foregroundStyle(.blue)
                        }
                        Text(formatDate(d))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                // 2. 纯图片参考（过滤视频，多图支持点击缩放与左右滑动）
                if !photoURLs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(photoURLs.prefix(6).enumerated()), id: \.offset) { idx, thumbURL in
                                Button {
                                    activeImageTarget = ImageTarget(urls: photoURLs, startIndex: idx)
                                } label: {
                                    ZStack(alignment: .bottomTrailing) {
                                        AsyncImage(url: thumbURL) { phase in
                                            switch phase {
                                            case .success(let img):
                                                img.resizable().scaledToFill()
                                            case .failure:
                                                Color(uiColor: .secondarySystemBackground)
                                                    .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
                                            default:
                                                Color(uiColor: .secondarySystemBackground)
                                                    .overlay(ProgressView().controlSize(.small))
                                            }
                                        }
                                        .frame(width: 82, height: 82)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))

                                        if idx == 5 && photoURLs.count > 6 {
                                            RoundedRectangle(cornerRadius: 8)
                                                .fill(Color.black.opacity(0.55))
                                                .frame(width: 82, height: 82)
                                                .overlay(
                                                    Text("+\(photoURLs.count - 6)")
                                                        .font(.subheadline.bold())
                                                        .foregroundStyle(.white)
                                                )
                                        } else {
                                            Image(systemName: "plus.magnifyingglass")
                                                .font(.system(size: 9, weight: .bold))
                                                .foregroundStyle(.white)
                                                .padding(3)
                                                .background(.black.opacity(0.6), in: Circle())
                                                .padding(3)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                HStack(alignment: .top, spacing: 10) {
                    // 3. 下载链接展示
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(links.enumerated()), id: \.offset) { _, lk in
                            HStack(spacing: 6) {
                                Text(lk.type.uppercased())
                                    .font(.system(size: 9, weight: .bold))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 3))
                                    .foregroundStyle(.blue)

                                if isLinkCopied(lk.url) {
                                    Text("✓ 已复制")
                                        .font(.system(size: 9, weight: .bold))
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(Color.green.opacity(0.15), in: RoundedRectangle(cornerRadius: 3))
                                        .foregroundStyle(.green)
                                }

                                if offlineStore.isOfflined(lk.url) {
                                    Text("✓ 已离线")
                                        .font(.system(size: 9, weight: .bold))
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(Color.purple.opacity(0.18), in: RoundedRectangle(cornerRadius: 3))
                                        .foregroundStyle(.purple)
                                }

                                Text(lk.url)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)

                                Spacer()

                                if OfflineHistoryStore.canSubmitOffline(lk.url, linkType: lk.type) {
                                    let isOff = offlineStore.isOfflined(lk.url)
                                    Button {
                                        offlineCategoryRequest = TelegramOfflineCategoryRequest(
                                            urls: [lk.url],
                                            title: firstLineTitle,
                                            isBatch: false
                                        )
                                    } label: {
                                        Text(isOff ? "已离线" : "离线")
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 4)
                                            .background(isOff ? Color.green.opacity(0.18) : Color.purple.opacity(0.18), in: Capsule())
                                            .foregroundStyle(isOff ? .green : .purple)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(!offlineStore.busyKey.isEmpty)
                                }

                                Button {
                                    copySingleLink(lk.url)
                                } label: {
                                    HStack(spacing: 2) {
                                        Image(systemName: isLinkCopied(lk.url) ? "checkmark" : "doc.on.doc")
                                        Text(isLinkCopied(lk.url) ? "已复制" : "复制")
                                    }
                                    .font(.system(size: 11, weight: .medium))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(isLinkCopied(lk.url) ? Color.green.opacity(0.15) : Color(uiColor: .tertiarySystemFill), in: Capsule())
                                    .foregroundStyle(isLinkCopied(lk.url) ? Color.green : Color.primary)
                                }
                            }
                            .padding(6)
                            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(isSelected ? Color.accentColor : Color(uiColor: .separator).opacity(0.4), lineWidth: isSelected ? 1.5 : 0.8)
        )
    }
}


// MARK: - 专属评论区讨论抽屉 (按需点击展开)
struct TelegramCommentsSheet: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var offlineStore = OfflineHistoryStore.shared
    @Environment(\.dismiss) private var dismiss

    let message: TelegramNativeMessage
    let onPlayVideo: (URL, String) -> Void
    let onShowImage: (URL) -> Void
    let onToast: (String) -> Void

    @State private var loading = true
    @State private var comments: [TelegramNativeComment] = []
    @State private var offlineLinks: [TelegramNativeOfflineLink] = []
    @State private var parentTitle: String = ""
    @State private var errorText: String?
    @State private var offlineCategoryRequest: TelegramOfflineCategoryRequest?

    var body: some View {
        NavigationStack {
            Group {
                if loading && comments.isEmpty {
                    ProgressView("正在加载评论讨论...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorText {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 36))
                            .foregroundStyle(.orange)
                        Text(errorText)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Button("重试") {
                            loadComments()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        // 1. 原帖信息卡片
                        Section {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("📌 原帖摘要")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.blue)
                                    Spacer()
                                    if let date = message.date {
                                        Text(date)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                if let text = message.text, !text.isEmpty {
                                    Text(text)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                        .lineLimit(4)
                                }
                            }
                            .padding(.vertical, 4)
                        }

                        // 2. 评论区提取的离线下载资源
                        if !offlineLinks.isEmpty {
                            Section(header: Label("评论区提取资源 (\(offlineLinks.count))", systemImage: "bolt.fill").foregroundStyle(.purple)) {
                                ForEach(offlineLinks) { lk in
                                    offlineLinkCard(lk, parentText: message.text)
                                }
                            }
                        }

                        // 3. 评论讨论列表
                        Section(header: Label("评论讨论 (\(comments.count))", systemImage: "bubble.left.and.bubble.right.fill")) {
                            if comments.isEmpty {
                                Text("暂无评论内容")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(comments) { c in
                                    commentRow(c)
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("评论讨论")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
            .sheet(item: $offlineCategoryRequest) { request in
                OfflineCategoryPickerSheet(title: "选择离线分类") { option in
                    guard let url = request.urls.first else { return }
                    Task {
                        await submitOffline(url: url, title: request.title, category: option.rawValue)
                    }
                }
            }
            .task {
                await offlineStore.ensureLoaded(client: model.apiClient)
                loadComments()
            }
        }
    }

    private func submitOffline(url: String, title: String?, category: String) async {
        guard let client = model.apiClient else { return }
        do {
            let task = try await offlineStore.submit(
                client: client,
                magnet: url,
                title: title,
                category: category
            )
            onToast("Offline submitted: " + task.targetDir)
        } catch {
            onToast("Offline failed: " + error.localizedDescription)
        }
    }

    private func loadComments() {
        guard let client = model.apiClient else { return }
        loading = true
        errorText = nil
        Task {
            do {
                let resp = try await client.telegramUserComments(
                    chatId: message.chatId,
                    messageId: message.id
                )
                await MainActor.run {
                    self.comments = resp.comments ?? []
                    self.offlineLinks = resp.offlineLinks ?? []
                    self.parentTitle = resp.parentTitle ?? ""
                    self.loading = false
                }
            } catch {
                await MainActor.run {
                    self.errorText = error.localizedDescription
                    self.loading = false
                }
            }
        }
    }

    private func offlineLinkCard(_ lk: TelegramNativeOfflineLink, parentText: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(linkBadgeTitle(lk.type))
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(linkBadgeColor(lk.type).opacity(0.18), in: Capsule())
                    .foregroundStyle(linkBadgeColor(lk.type))

                if let code = lk.code, !code.isEmpty {
                    Text("提取码: \(code)")
                        .font(.caption2.weight(.bold).monospaced())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.15), in: Capsule())
                        .foregroundStyle(.orange)
                }
                Spacer()
            }

            Text(lk.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)

            Text(lk.url)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            HStack(spacing: 8) {
                if OfflineHistoryStore.canSubmitOffline(lk.url, linkType: lk.type) {
                    let isOff = offlineStore.isOfflined(lk.url)
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        offlineCategoryRequest = TelegramOfflineCategoryRequest(
                            urls: [lk.url],
                            title: lk.name,
                            isBatch: false
                        )
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isOff ? "checkmark.icloud.fill" : "icloud.and.arrow.down")
                            Text(isOff ? "已离线" : "离线")
                        }
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(isOff ? Color.green : Color.purple, in: Capsule())
                        .foregroundStyle(.white)
                    }
                    .disabled(!offlineStore.busyKey.isEmpty)
                }

                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    let clean = lk.textWithoutLinks ?? removeURLs(parentText ?? lk.name)
                    let textToCopy = (lk.code != nil && !clean.contains(lk.code!)) ? "\(clean)\n提取码: \(lk.code!)" : clean
                    UIPasteboard.general.string = textToCopy
                    onToast("📄 已复制文本（无链接）")
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.text")
                        Text("复制文本")
                    }
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.blue, in: Capsule())
                    .foregroundStyle(.white)
                }

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    let isDirect = lk.url.hasPrefix("magnet:") || lk.url.hasPrefix("ed2k:") || lk.url.hasPrefix("thunder:")
                    let linkStr = (!isDirect && lk.code != nil) ? "\(lk.url) 提取码: \(lk.code!)" : lk.url
                    UIPasteboard.general.string = linkStr
                    onToast("🔗 已复制下载链接")
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "link")
                        Text("复制链接")
                    }
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                    .foregroundStyle(.primary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func commentRow(_ c: TelegramNativeComment) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill(Color.accentColor.opacity(0.8))
                    .frame(width: 24, height: 24)
                    .overlay {
                        Text((c.senderName ?? "U").prefix(1).uppercased())
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                    }
                Text(c.senderName ?? "Telegram 用户")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let date = c.date {
                    Text(date.suffix(8))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if let text = c.text, !text.isEmpty {
                Text(text)
                    .font(.body)
                    .foregroundStyle(.primary)
            }

            if c.isVideo == true, let video = c.video, let url = model.apiClient?.telegramUserStreamURL(chatId: c.chatId ?? message.chatId, messageId: c.id) {
                Button {
                    onPlayVideo(url, video.fileName ?? "评论区视频")
                } label: {
                    HStack {
                        Image(systemName: "play.circle.fill")
                        Text("播放视频: \(video.fileName ?? "视频")")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.blue)
                }
            }

            if c.hasPhoto == true, let thumbURL = model.apiClient?.telegramUserThumbURL(chatId: c.chatId ?? message.chatId, messageId: c.id) {
                AsyncImage(url: thumbURL) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFit().frame(maxHeight: 160).cornerRadius(8)
                            .onTapGesture { onShowImage(thumbURL) }
                    }
                }
            }

            if let cLinks = c.offlineLinks, !cLinks.isEmpty {
                ForEach(cLinks) { cl in
                    offlineLinkCard(cl, parentText: c.text)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func removeURLs(_ text: String) -> String {
        var t = text
        // 1. 解开 Markdown 链接 [标签](链接) -> 标签
        t = t.replacingOccurrences(of: #"\x5B([^\x5D\r\n]+)\x5D\([^\)\r\n]+\)"#, with: "$1", options: .regularExpression)
        // 2. 剥离 Markdown 格式装饰字符
        t = t.replacingOccurrences(of: #"[`\*_~]"#, with: "", options: .regularExpression)
        // 3. 剥离网络与离线协议链接
        t = t.replacingOccurrences(of: "https?://\\S+", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "magnet:\\?\\S+", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "ed2k://\\S+", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "thunder://\\S+", with: "", options: .regularExpression)
        let lines = t.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let res = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return res.isEmpty ? text : res
    }

    private func linkBadgeTitle(_ type: String) -> String {
        switch type {
        case "magnet": return "🧲 磁力链"
        case "115": return "📦 115网盘"
        case "quark": return "⚡ 夸克网盘"
        case "baidu": return "☁️ 百度网盘"
        case "pikpak": return "🚀 PikPak"
        case "ed2k": return "🐴 电驴"
        case "thunder": return "⚡ 迅雷"
        case "aliyun": return "📂 阿里"
        case "uc": return "🛸 UC"
        case "xunlei": return "🌩️ 迅雷云"
        default: return "🔗 离线下载"
        }
    }

    private func linkBadgeColor(_ type: String) -> Color {
        switch type {
        case "magnet": return .red
        case "115": return .orange
        case "quark": return .blue
        case "baidu": return .teal
        case "pikpak": return .indigo
        case "ed2k": return .brown
        case "thunder", "xunlei": return .cyan
        case "aliyun": return .purple
        case "uc": return .green
        default: return .secondary
        }
    }

}


// MARK: - 原生手势缩放多图查看器 (左右滑动切换 / 双击放大 / 捏合缩放 / 拖拽平移)

struct TelegramZoomableImageViewer: View {
    let urls: [URL]
    let onClose: () -> Void

    @State private var currentIndex: Int

    init(urls: [URL], startIndex: Int = 0, onClose: @escaping () -> Void) {
        self.urls = urls
        self.onClose = onClose
        let clamped = min(max(0, startIndex), max(0, urls.count - 1))
        _currentIndex = State(initialValue: clamped)
    }

    init(url: URL, onClose: @escaping () -> Void) {
        self.init(urls: [url], startIndex: 0, onClose: onClose)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if urls.count > 1 {
                    TabView(selection: $currentIndex) {
                        ForEach(Array(urls.enumerated()), id: \.offset) { idx, itemURL in
                            TelegramZoomableSinglePage(url: itemURL)
                                .tag(idx)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .automatic))
                } else if let first = urls.first {
                    TelegramZoomableSinglePage(url: first)
                }
            }
            .navigationTitle(urls.count > 1 ? "图片预览 (\(currentIndex + 1)/\(urls.count))" : "图片预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") {
                        onClose()
                    }
                    .foregroundStyle(.white)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if urls.indices.contains(currentIndex) {
                        Button {
                            UIPasteboard.general.string = urls[currentIndex].absoluteString
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .foregroundStyle(.white)
                        }
                        .accessibilityLabel("复制图片链接")
                    }
                }
            }
        }
    }
}

private struct TelegramZoomableSinglePage: View {
    let url: URL

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFit()
                            .scaleEffect(scale)
                            .offset(offset)
                            .gesture(
                                MagnificationGesture()
                                    .onChanged { value in
                                        let delta = value / lastScale
                                        lastScale = value
                                        scale = min(max(scale * delta, 1.0), 5.0)
                                    }
                                    .onEnded { _ in
                                        lastScale = 1.0
                                        if scale <= 1.02 {
                                            withAnimation(.spring()) {
                                                scale = 1.0
                                                offset = .zero
                                                lastOffset = .zero
                                            }
                                        }
                                    }
                                    .simultaneously(with:
                                        DragGesture(minimumDistance: scale > 1.05 ? 4 : 1000)
                                            .onChanged { value in
                                                if scale > 1.05 {
                                                    offset = CGSize(
                                                        width: lastOffset.width + value.translation.width,
                                                        height: lastOffset.height + value.translation.height
                                                    )
                                                }
                                            }
                                            .onEnded { _ in
                                                if scale > 1.05 {
                                                    lastOffset = offset
                                                } else {
                                                    withAnimation(.spring()) {
                                                        offset = .zero
                                                        lastOffset = .zero
                                                    }
                                                }
                                            }
                                    )
                            )
                            .onTapGesture(count: 2) {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                    if scale > 1.2 {
                                        scale = 1.0
                                        offset = .zero
                                        lastOffset = .zero
                                    } else {
                                        scale = 2.5
                                    }
                                }
                            }
                    case .failure:
                        VStack(spacing: 8) {
                            Image(systemName: "photo")
                                .font(.system(size: 40))
                                .foregroundStyle(.white.opacity(0.6))
                            Text("图片加载失败")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.6))
                        }
                    default:
                        ProgressView()
                            .tint(.white)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
    }
}
