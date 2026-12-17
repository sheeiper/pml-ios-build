import Foundation

// MARK: - 待归纳 / 已归纳条目模型

enum PendingAssignmentSource: String, Hashable {
    case none
    case matchedModule
    case matchedAuthor
    case matchedAlias
    case manual
    case propagated

    var badgeText: String {
        switch self {
        case .none: return "未指定"
        case .matchedModule: return "命中模块"
        case .matchedAuthor: return "✨ 命中作者"
        case .matchedAlias: return "🏷️ 别名命中"
        case .manual: return "✋ 手动指定"
        case .propagated: return "🔗 同作者联动"
        }
    }
}

struct PendingCurationItem: Identifiable, Hashable {
    let entry: RemoteBrowserEntry
    var assignmentSource: PendingAssignmentSource = .none
    var matchedAuthorId: String? = nil
    var matchedAuthor: String? = nil
    var matchedAlias: String? = nil
    var matchedCategoryPath: String? = nil
    var matchedCategoryName: String? = nil
    /// 启用模块内的目标目录，不含当前条目名称。
    /// 非空即属于「已归纳」，为空即属于「待归纳」
    var targetDirectory: String? = nil
    /// 从文件名提取的候选作者词（3~5 个，用于待归纳卡片快速点选）
    var candidateAuthorChips: [String] = []
    /// 标记是否已完成深度分析（用于秒开加载与按需即时分析）
    var isAnalyzed: Bool = false

    var id: String { entry.path }
    var isAssigned: Bool {
        guard let targetDirectory else { return false }
        return !targetDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var finalMoveTargetPath: String? {
        guard let dir = targetDirectory, !dir.isEmpty else { return nil }
        let trimmedDir = dir.hasSuffix("/") ? String(dir.dropLast()) : dir
        return "\(trimmedDir)/\(entry.name)"
    }
}

struct ModuleDestination: Identifiable, Hashable {
    var id: String { path }
    let cleanName: String
    let fullDisplayName: String
    let path: String
}

// MARK: - 已整理库作者索引实体

struct ModuleAuthorEntry: Identifiable, Hashable {
    let id: String
    let canonicalName: String
    let directoryPath: String?
    let categoryPath: String?
    let aliases: [String]
}

// MARK: - 智能收纳分析引擎（对齐 Web mediaOrganizer.ts）

enum MediaOrganizer {
    /// 通用降噪停用词（全小写）
    static let universalStopwords: Set<String> = [
        // 1. 画质与编码规格
        "1080p", "720p", "4k", "2k", "2160p", "60fps", "120fps", "hdr", "hevc", "avc",
        "h264", "h265", "x264", "x265", "10bit", "8bit", "mp4", "mkv", "avi", "wmv",
        "flv", "mov", "zip", "rar", "7z",
        // 2. 字幕、汉化与制作标签
        "中文字幕", "中字", "熟肉", "生肉", "个人汉化", "汉化", "精翻", "机翻", "双语", "简繁",
        "无修", "去码", "步兵", "骑兵", "ai修复", "ai超分", "ai增强", "4k修复", "4k增强", "8k修复",
        "完全版", "合集", "重置版", "重制版", "特典", "未删减", "汉化组", "字幕组", "制作组",
        "扫图组", "搬运", "首发", "原档", "无水印", "流出", "泄密", "最新", "顶尖", "极品",
        "女神", "福利", "资源", "开票", "门票", "精品推荐", "定制作品", "无套", "深插", "自慰", "双插",
        // 3. 平台与常见泛标签
        "dl版", "fanbox", "patreon", "fantia", "booth", "gumroad", "ci-en",
        "c100", "c101", "c102", "c103", "c104", "c99", "c98", "c97", "c96", "comic1", "comiket",
        "丝袜", "网袜", "情趣丝袜", "黑丝", "白丝", "裸舞", "巨乳", "大奶",
        "肥臀", "美臀", "蜜桃臀", "御姐", "萝莉", "少女", "可爱", "女同", "女女", "互玩",
        "可甜可盐", "童颜巨乳", "九头身", "天然豪乳", "大尺度", "网黄", "网红", "福利姬",
        "顶级", "反差", "母狗", "校花", "学生妹", "嫩妹", "口爆", "内射", "中出",
        // 4. 系统与占位关键字
        "pending", "未分类", "新建文件夹", "新建文件", "download", "inbox", "vault",
    ]

    static func cleanCategoryName(_ raw: String) -> String {
        let leaf = raw.split(separator: "/").last.map(String.init) ?? raw
        let noBrace = leaf.trimmingCharacters(in: CharacterSet(charactersIn: "{}｛｝ "))
        // 去除前缀编号，如 "1-国产"、"1 -女优合集"、"99-平台合集"
        if let range = noBrace.range(of: "^\\d+\\s*[-_.]\\s*", options: .regularExpression) {
            let stripped = String(noBrace[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !stripped.isEmpty { return stripped }
        }
        return noBrace
    }

    static func isStopword(_ text: String, customWords: Set<String>) -> Bool {
        let t = text.trimmingCharacters(in: CharacterSet(charactersIn: "#@ \t\r\n")).lowercased()
        if t.isEmpty || t.count < 2 { return true }
        if universalStopwords.contains(t) || customWords.contains(t) { return true }
        // 纯数字 / 日期 / 编号
        if t.range(of: "^[0-9._\\-年月日号]+$", options: .regularExpression) != nil { return true }
        // 分辨率规格（如 1920x1080）
        if t.range(of: "^\\d{3,4}[x*]\\d{3,4}$", options: .regularExpression) != nil { return true }
        // 媒体数量标记（如 33v, 319p, 8v+12p, 65套）
        if t.range(of: "^\\d+[vp套集部张]+$", options: .regularExpression) != nil { return true }
        // 字幕/汉化组后缀
        if t.hasSuffix("汉化组") || t.hasSuffix("字幕组") || t.hasSuffix("制作组") || t.hasSuffix("扫图组") {
            return true
        }
        return false
    }

    static func splitAuthorAliases(_ authorName: String, customWords: Set<String>) -> [String] {
        let clean = authorName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return [] }
        var aliases: [String] = []
        var seen: Set<String> = []

        func push(_ candidate: String) {
            let sub = candidate.trimmingCharacters(in: CharacterSet(charactersIn: "#【】[]()（） "))
            let key = sub.lowercased()
            if sub.count >= 2 && !isStopword(sub, customWords: customWords) && !seen.contains(key) {
                seen.insert(key)
                aliases.append(sub)
            }
        }

        // 1. 提取圆括号内别名，如 "Tony (T2)"
        if let regex = try? NSRegularExpression(pattern: "[（(]([^()（）]+)[)）]") {
            let ns = clean as NSString
            for match in regex.matches(in: clean, range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges > 1 {
                push(ns.substring(with: match.range(at: 1)))
            }
        }
        let withoutParen = clean.replacingOccurrences(of: "[（(][^()（）]+[)）]", with: " ", options: .regularExpression)

        // 2. 按常见分隔符切片：/、／、\、&、+、×、*、|、_、·、顿号
        let parts = withoutParen.components(separatedBy: CharacterSet(charactersIn: "/／\\&+×*|_·、"))
        for p in parts {
            push(p)
        }
        return aliases
    }

    /// 提取所有被括号包裹的标签片段（【】[]「」『』()（）），自动去除前导 # 并过滤停用词
    static func extractBracketTokens(_ name: String, customWords: Set<String>) -> [String] {
        guard !name.isEmpty else { return [] }
        let pattern = "[【\\[「『(（]([^【】\\[\\]「」『』()（）]+)[】\\]」』)）]"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = name as NSString
        var result: [String] = []
        var seen: Set<String> = []
        for match in regex.matches(in: name, range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges > 1 {
            let raw = ns.substring(with: match.range(at: 1))
                .trimmingCharacters(in: CharacterSet(charactersIn: "# \t"))
            let key = raw.lowercased()
            if !raw.isEmpty && !isStopword(raw, customWords: customWords) && !seen.contains(key) {
                seen.insert(key)
                result.append(raw)
            }
        }
        return result
    }

    /// 从文件名提取作者名与文件名称分段候选胶囊
    /// 逻辑：按现有识别逻辑优先匹配（括号词、竖线、#标签、前置特征词），再追加全面文件名分段，让用户拥有丰富的候选选择
    static func extractAuthorCandidates(_ name: String, customWords: Set<String>) -> [String] {
        let baseName: String
        if let dot = name.lastIndex(of: "."), name.distance(from: dot, to: name.endIndex) <= 5 {
            baseName = String(name[..<dot])
        } else {
            baseName = name
        }

        var candidates: [String] = []
        var seen: Set<String> = []

        func add(_ raw: String) {
            var cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "#@【】[]「」『』()（）{}｛｝《》｜|_-~～·.。，,;；:：!！?？\\/ 　\t\r\n"))
            // 去除前导纯数字、下划线、破折号、点号
            if let range = cleaned.range(of: "^[0-9._\\-\\s]+", options: .regularExpression) {
                cleaned = String(cleaned[range.upperBound...])
            }
            // 去除尾部数字后缀（如 gougou13-5 中的 -5，或 _01, -001）
            if let range = cleaned.range(of: "[-_][0-9]+$", options: .regularExpression) {
                cleaned = String(cleaned[..<range.lowerBound])
            }
            let key = cleaned.lowercased()
            guard cleaned.count >= 2, cleaned.count <= 24,
                  !isStopword(cleaned, customWords: customWords),
                  !seen.contains(key) else { return }
            seen.insert(key)
            candidates.append(cleaned)
        }

        // 1. 【优先匹配】括号内词条最高优先级（如 【#小仙云】、「一只顶美」）
        for token in extractBracketTokens(baseName, customWords: customWords) {
            add(token)
        }

        // 2. 【优先匹配】竖线分隔片段（如 頂級嫵媚女神｜Beauty0827｜...）
        if baseName.contains("｜") || baseName.contains("|") {
            let segs = baseName.components(separatedBy: CharacterSet(charactersIn: "｜|"))
            for seg in segs {
                add(seg)
            }
        }

        // 3. 【优先匹配】#Hashtag 标签（如 #魔鬼爱 #Uaijie）
        if let hashRegex = try? NSRegularExpression(pattern: "#([^\\s#【】\\[\\]「」()（）]+)") {
            let ns = baseName as NSString
            for match in hashRegex.matches(in: baseName, range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges > 1 {
                add(ns.substring(with: match.range(at: 1)))
            }
        }

        // 4. 【优先匹配】自然分词提取（针对特征前缀，如 ST开票gougou13-5、cookie522-12、杏吧渣男1-...）
        var stripped = baseName
        // 去除最开头的【...】或 [...] 如果它包含的是停用词（如【AI增强】）
        if let regex = try? NSRegularExpression(pattern: "^[【\\[「『(（][^】\\]」』)）]+[】\\]」』)）]") {
            let ns = stripped as NSString
            let match = regex.firstMatch(in: stripped, range: NSRange(location: 0, length: ns.length))
            if let match {
                let inside = ns.substring(with: match.range)
                if isStopword(inside, customWords: customWords) {
                    stripped = ns.substring(from: match.range.length)
                }
            }
        }
        // 去除前导装饰词/推广词（如 ST开票、ST-、✅、❤️等）
        if let regex = try? NSRegularExpression(pattern: "^[✅❤️⭐⭕❣️\\s]*(ST[-_ ]?|ST开票|ST门票|ST站|开票|门票|精品推荐)+[✅❤️⭐⭕❣️\\s]*", options: .caseInsensitive) {
            let ns = stripped as NSString
            let match = regex.firstMatch(in: stripped, range: NSRange(location: 0, length: ns.length))
            if let match {
                stripped = ns.substring(from: match.range.length)
            }
        }
        // 去除前置 Emoji
        stripped = stripped.trimmingCharacters(in: CharacterSet(charactersIn: "✅❤️⭐⭕❣️ \t"))

        // 分词扫描
        let tokens = stripped.components(separatedBy: CharacterSet(charactersIn: " \t_·,，、;；"))
        for tok in tokens where !tok.isEmpty {
            // 匹配英数混合或英文作者名（如 gougou13、cookie522、xiaowan_xx）
            if let match = tok.range(of: "^[a-zA-Z0-9_\\-]+", options: .regularExpression) {
                add(String(tok[match]))
            }
            // 匹配紧跟数字/横杠的中文作者（如 杏吧渣男1-今天...）
            if let match = tok.range(of: "^[\\u4e00-\\u9fa5]{2,6}(?=[0-9\\-])", options: .regularExpression) {
                add(String(tok[match]))
            }
            if tok.count >= 2 && tok.count <= 8 {
                add(tok)
            }
        }

        // 5. 【新增拓展：全面文件名分段（Filename Segmentation）】
        // 按常见分隔符切成碎片，让用户有更丰富的词段选择
        let delimiterChars = CharacterSet(charactersIn: " \u{3000}\t\r\n-_—–－.~～·,，、;；:：/\\+*&@#｜|【】[]「」『』()（）{}｛｝《》")
        let segmentedChunks = stripped.components(separatedBy: delimiterChars)
        for chunk in segmentedChunks {
            let trimmed = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                add(trimmed)
            }
        }

        // 对原始 baseName 也补充一次分段切分（避免 stripped 误伤某些段落）
        let baseChunks = baseName.components(separatedBy: delimiterChars)
        for chunk in baseChunks {
            let trimmed = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                add(trimmed)
            }
        }

        // 6. 【自然语言词语细分】（对中文/英文复合段落，按系统自然语言分词）
        let fullRange = stripped.startIndex..<stripped.endIndex
        stripped.enumerateSubstrings(in: fullRange, options: [.byWords, .localized]) { substring, _, _, _ in
            if let sub = substring, sub.count >= 2, sub.count <= 12 {
                add(sub)
            }
        }

        // 7. 兜底策略：如果仍未提取出任何有效候选词，截取首个自然词前 2~5 个字符
        if candidates.isEmpty, !stripped.isEmpty {
            let fallbackChunk = stripped.components(separatedBy: delimiterChars).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? stripped
            if fallbackChunk.count >= 2 {
                let candidateLen = min(5, fallbackChunk.count)
                let sub = String(fallbackChunk.prefix(candidateLen))
                add(sub)
            }
        }

        // 提供多达 18 个候选词供用户快速点选横滑
        return Array(candidates.prefix(18))
    }

    static func analyzePendingEntry(
        _ entry: RemoteBrowserEntry,
        authors: [ModuleAuthorEntry],
        customFilterWords: [String]
    ) -> PendingCurationItem {
        let customSet = Set(customFilterWords.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })
        let candidates = extractAuthorCandidates(entry.name, customWords: customSet)

        // 先对文件名移除自定义过滤词再匹配
        var cleanedName = entry.name
        for fw in customFilterWords where !fw.trimmingCharacters(in: .whitespaces).isEmpty {
            cleanedName = cleanedName.replacingOccurrences(of: fw, with: " ", options: .caseInsensitive)
        }

        // 仅在已整理库存在真实目录路径的作者中优先匹配（避免漫画作者干扰）
        let moduleAuthors = authors.filter { $0.directoryPath != nil && !($0.directoryPath?.isEmpty ?? true) }

        // 构建快速索引
        var canonicalMap: [String: ModuleAuthorEntry] = [:]
        var aliasMap: [String: (author: ModuleAuthorEntry, alias: String)] = [:]
        for author in moduleAuthors {
            let key = author.canonicalName.trimmingCharacters(in: CharacterSet(charactersIn: "【】[]()（）# ")).lowercased()
            if !key.isEmpty { canonicalMap[key] = author }
            for alias in author.aliases {
                let aKey = alias.lowercased()
                if aKey.count >= 2 && aliasMap[aKey] == nil {
                    aliasMap[aKey] = (author, alias)
                }
            }
        }

        // 1. 优先通过括号词条精准匹配已有作者 / 别名
        let bracketTokens = extractBracketTokens(cleanedName, customWords: customSet)
        for token in bracketTokens {
            let key = token.lowercased()
            if let hit = canonicalMap[key], let vp = hit.directoryPath {
                return PendingCurationItem(
                    entry: entry,
                    assignmentSource: .matchedAuthor,
                    matchedAuthorId: hit.id,
                    matchedAuthor: hit.canonicalName,
                    matchedAlias: nil,
                    matchedCategoryPath: hit.categoryPath,
                    matchedCategoryName: hit.categoryPath.map { cleanCategoryName($0) },
                    targetDirectory: vp,
                    candidateAuthorChips: candidates,
                    isAnalyzed: true
                )
            }
            if let aliasHit = aliasMap[key], let vp = aliasHit.author.directoryPath {
                return PendingCurationItem(
                    entry: entry,
                    assignmentSource: .matchedAlias,
                    matchedAuthorId: aliasHit.author.id,
                    matchedAuthor: aliasHit.author.canonicalName,
                    matchedAlias: aliasHit.alias,
                    matchedCategoryPath: aliasHit.author.categoryPath,
                    matchedCategoryName: aliasHit.author.categoryPath.map { cleanCategoryName($0) },
                    targetDirectory: vp,
                    candidateAuthorChips: candidates,
                    isAnalyzed: true
                )
            }
        }

        // 2. 全文件名包含匹配（按作者名长度降序，避免短名误伤）
        let lowerCleaned = cleanedName.lowercased()
        for author in moduleAuthors.sorted(by: { $0.canonicalName.count > $1.canonicalName.count }) where author.canonicalName.count >= 2 {
            let cleanAuthor = author.canonicalName.trimmingCharacters(in: CharacterSet(charactersIn: "【】[]()（）# ")).lowercased()
            if !isStopword(cleanAuthor, customWords: customSet),
               lowerCleaned.contains(cleanAuthor),
               let vp = author.directoryPath {
                return PendingCurationItem(
                    entry: entry,
                    assignmentSource: .matchedAuthor,
                    matchedAuthorId: author.id,
                    matchedAuthor: author.canonicalName,
                    matchedAlias: nil,
                    matchedCategoryPath: author.categoryPath,
                    matchedCategoryName: author.categoryPath.map { cleanCategoryName($0) },
                    targetDirectory: vp,
                    candidateAuthorChips: candidates,
                    isAnalyzed: true
                )
            }
        }
        // 别名包含匹配
        let sortedAliases = aliasMap.values.sorted { $0.alias.count > $1.alias.count }
        for item in sortedAliases where item.alias.count >= 2 {
            let lowerAlias = item.alias.lowercased()
            if !isStopword(lowerAlias, customWords: customSet),
               lowerCleaned.contains(lowerAlias),
               let vp = item.author.directoryPath {
                return PendingCurationItem(
                    entry: entry,
                    assignmentSource: .matchedAlias,
                    matchedAuthorId: item.author.id,
                    matchedAuthor: item.author.canonicalName,
                    matchedAlias: item.alias,
                    matchedCategoryPath: item.author.categoryPath,
                    matchedCategoryName: item.author.categoryPath.map { cleanCategoryName($0) },
                    targetDirectory: vp,
                    candidateAuthorChips: candidates,
                    isAnalyzed: true
                )
            }
        }

        return PendingCurationItem(entry: entry, candidateAuthorChips: candidates, isAnalyzed: true)
    }
}
