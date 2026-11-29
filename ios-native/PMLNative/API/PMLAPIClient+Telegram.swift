import Foundation

extension PMLAPIClient {
    // MARK: - Telegram 对话与订阅 API

    struct TelegramDialogsResponse: Decodable {
        let ok: Bool
        let folders: [TelegramNativeFolder]?
        let dialogs: [TelegramNativeDialog]?
        let error: String?
    }

    struct TelegramSubscriptionsResponse: Decodable {
        let ok: Bool
        let subscribedIds: [Int64]?
        let error: String?

        enum CodingKeys: String, CodingKey {
            case ok, error
            case subscribedIds = "subscribed_ids"
        }
    }

    struct TelegramToggleSubResponse: Decodable {
        let ok: Bool
        let chatId: Int64?
        let isSubscribed: Bool?
        let config: TelegramNativeChannelConfig?
        let error: String?

        enum CodingKeys: String, CodingKey {
            case ok, error, config
            case chatId = "chat_id"
            case isSubscribed = "is_subscribed"
        }
    }

    struct TelegramUpdateConfigResponse: Decodable {
        let ok: Bool
        let chatId: Int64?
        let config: TelegramNativeChannelConfig?
        let error: String?

        enum CodingKeys: String, CodingKey {
            case ok, error, config
            case chatId = "chat_id"
        }
    }

    struct TelegramMessagesResponse: Decodable {
        let ok: Bool
        let messages: [TelegramNativeMessage]?
        let hasMore: Bool?
        let nextOffsetId: Int64?
        let readInboxMaxId: Int64?
        let firstUnreadMsgId: Int64?
        let error: String?

        enum CodingKeys: String, CodingKey {
            case ok, messages, error
            case hasMore = "has_more"
            case nextOffsetId = "next_offset_id"
            case readInboxMaxId = "read_inbox_max_id"
            case firstUnreadMsgId = "first_unread_msg_id"
        }
    }

    struct TelegramMessagesPage {
        let messages: [TelegramNativeMessage]
        let hasMore: Bool
        let nextOffsetId: Int64
    }

    /// 获取所有对话列表及文件夹分类（包含 `is_subscribed` 标识）
    func telegramUserDialogs() async throws -> (folders: [TelegramNativeFolder], dialogs: [TelegramNativeDialog]) {
        let resp: TelegramDialogsResponse = try await command("telegram_user_list_dialogs", arguments: [:])
        guard resp.ok else {
            throw APIError.server(resp.error ?? "获取 Telegram 对话列表失败")
        }
        return (resp.folders ?? [], resp.dialogs ?? [])
    }

    /// 获取已订阅频道 ID 列表
    func telegramUserSubscriptions() async throws -> [Int64] {
        let resp: TelegramSubscriptionsResponse = try await command("telegram_user_subscriptions", arguments: [:])
        guard resp.ok else {
            throw APIError.server(resp.error ?? "获取订阅列表失败")
        }
        return resp.subscribedIds ?? []
    }

    /// 切换某个频道的订阅状态（订阅时可直接指定 mode: chat / videos / downloads）
    func telegramToggleSubscription(
        chatId: Int64,
        mode: String? = nil,
        subscribe: Bool? = nil
    ) async throws -> (isSubscribed: Bool, config: TelegramNativeChannelConfig?) {
        var args: [String: Any] = ["chat_id": chatId]
        if let mode { args["mode"] = mode }
        if let subscribe { args["subscribe"] = subscribe }
        let resp: TelegramToggleSubResponse = try await command("telegram_user_toggle_subscription", arguments: args)
        guard resp.ok else {
            throw APIError.server(resp.error ?? "切换订阅失败")
        }
        return (resp.isSubscribed ?? false, resp.config)
    }

    /// 更新频道订阅过滤配置（含绑定模式 mode）
    func telegramUpdateSubscriptionConfig(chatId: Int64, config: TelegramNativeChannelConfig) async throws -> TelegramNativeChannelConfig {
        let resp: TelegramUpdateConfigResponse = try await command("telegram_user_update_subscription", arguments: [
            "chat_id": chatId,
            "config": [
                "mode": config.mode,
                "show_videos": config.showVideos,
                "show_photos": config.showPhotos,
                "show_links": config.showLinks,
                "penetrate_comments": config.penetrateComments,
                "filter_ads": config.filterAds,
                "filter_duplicates": config.filterDuplicates
            ]
        ])
        guard resp.ok, let cfg = resp.config else {
            throw APIError.server(resp.error ?? "更新频道配置失败")
        }
        return cfg
    }

    /// 获取指定会话的过滤后纯净消息流（含后端分页游标）
    func telegramUserMessages(
        chatId: Int64,
        offsetId: Int64 = 0,
        limit: Int = 30,
        filterAds: Bool = true,
        filterDuplicates: Bool = true,
        config: TelegramNativeChannelConfig? = nil
    ) async throws -> TelegramMessagesPage {
        var args: [String: Any] = [
            "chat_id": chatId,
            "offset_id": offsetId,
            "limit": limit,
            "filter_ads": filterAds,
            "filter_duplicates": filterDuplicates
        ]
        if let config = config {
            args["mode"] = config.mode
            args["show_videos"] = config.showVideos
            args["show_photos"] = config.showPhotos
            args["show_links"] = config.showLinks
            args["penetrate_comments"] = config.penetrateComments
        }
        let resp: TelegramMessagesResponse = try await command("telegram_user_list_messages", arguments: args)
        guard resp.ok else {
            throw APIError.server(resp.error ?? "获取 Telegram 消息失败")
        }
        let msgs = resp.messages ?? []
        let nextOffset = resp.nextOffsetId ?? (msgs.map(\.id).min() ?? 0)
        let hasMore = resp.hasMore ?? (msgs.count >= limit && nextOffset > 1)
        return TelegramMessagesPage(messages: msgs, hasMore: hasMore, nextOffsetId: nextOffset)
    }

    /// 获取视频的原画 206 Range 流媒体直放 URL
    func telegramUserStreamURL(chatId: Int64, messageId: Int64) -> URL? {
        guard var components = URLComponents(url: configuration.baseURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.path = "/api/telegram-user-stream/\(chatId)/\(messageId)"
        return components.url
    }

    /// 获取某条消息的按需评论列表与评论内提取的离线链接
    func telegramUserComments(
        chatId: Int64,
        messageId: Int64,
        offsetId: Int64 = 0,
        limit: Int = 50
    ) async throws -> TelegramNativeCommentsResponse {
        let args: [String: Any] = [
            "chat_id": chatId,
            "message_id": messageId,
            "offset_id": offsetId,
            "limit": limit
        ]
        let resp: TelegramNativeCommentsResponse = try await command("telegram_user_list_comments", arguments: args)
        guard resp.ok else {
            throw APIError.server(resp.error ?? "获取评论列表失败")
        }
        return resp
    }

    /// 获取图片/视频缩略图 URL
    func telegramUserThumbURL(chatId: Int64, messageId: Int64) -> URL? {
        guard var components = URLComponents(url: configuration.baseURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.path = "/api/telegram-user-thumb/\(chatId)/\(messageId)"
        return components.url
    }

    struct TelegramReadAckResponse: Decodable {
        let ok: Bool
        let chatId: Int64?
        let maxId: Int64?
        let error: String?

        enum CodingKeys: String, CodingKey {
            case ok, error
            case chatId = "chat_id"
            case maxId = "max_id"
        }
    }

    /// 一键将指定频道/会话标记为已读（同步官方 Telegram 服务器）
    @discardableResult
    func telegramUserMarkRead(chatId: Int64, maxId: Int64? = nil) async throws -> Bool {
        var args: [String: Any] = ["chat_id": chatId]
        if let maxId {
            args["max_id"] = maxId
        }
        let resp: TelegramReadAckResponse = try await command("telegram_user_read_acknowledge", arguments: args)
        guard resp.ok else {
            throw APIError.server(resp.error ?? "标记已读失败")
        }
        return true
    }
}
