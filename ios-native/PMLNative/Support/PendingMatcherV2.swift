import Foundation

/// 五大模块枚举（用于待收纳整理 2 级内联快捷选区与智能匹配）。
enum PendingModuleKind: String, CaseIterable, Identifiable {
    case movies
    case creators
    case collections
    case galleries
    case comics

    var id: String { rawValue }

    var label: String {
        switch self {
        case .movies: return "影视库"
        case .creators: return "创作者"
        case .collections: return "专题合集"
        case .galleries: return "写真图集"
        case .comics: return "漫画"
        }
    }

    var symbol: String {
        switch self {
        case .movies: return "film.stack.fill"
        case .creators: return "person.2.fill"
        case .collections: return "square.stack.3d.up.fill"
        case .galleries: return "photo.on.rectangle.angled"
        case .comics: return "book.closed.fill"
        }
    }

    /// 创作者/图集新建子目录时是否自动套【】书名号
    var usesBracketsForCreator: Bool {
        self == .creators
    }
}

struct PendingModuleSubOption: Identifiable, Hashable {
    let id: String
    let label: String
    let path: String
}

struct PendingV2Context {
    let modules: [LibraryModuleInfo]
    let studios: [CreatorStudioStat]
    let creators: [CreatorSummaryV2]
    let channels: [CollectionChannelStat]
    let galleryModels: [GalleryModelStat]

    static let empty = PendingV2Context(
        modules: [],
        studios: [],
        creators: [],
        channels: [],
        galleryModels: []
    )

    var isLoaded: Bool { !modules.isEmpty }

    static func isComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\\")
    }

    func rootPaths(for kind: PendingModuleKind) -> [String] {
        var seen = Set<String>()
        return modules.filter { $0.enabled && $0.kind == kind.rawValue }
            .flatMap(\.allPaths)
            .map { $0 == "/" ? $0 : $0.replacingOccurrences(of: "/+$", with: "", options: .regularExpression) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    var availableKinds: [PendingModuleKind] {
        PendingModuleKind.allCases.filter { !rootPaths(for: $0).isEmpty }
    }

    // 自动匹配只处理唯一目录，多个路径由用户明确选择。
    func rootPath(for kind: PendingModuleKind) -> String {
        let paths = rootPaths(for: kind)
        return paths.count == 1 ? paths[0] : ""
    }

    static func allows(_ path: String, modules: [LibraryModuleInfo]) -> Bool {
        guard !path.isEmpty, !path.contains("//"),
              path.split(separator: "/").allSatisfy({ isComponent(String($0)) }) else { return false }
        return modules.contains { module in
            module.enabled && module.allPaths.contains { root in
                let prefix = root.hasSuffix("/") ? root : root + "/"
                return path == root || path + "/" == prefix || path.hasPrefix(prefix)
            }
        }
    }

    func subOptions(for kind: PendingModuleKind) -> [PendingModuleSubOption] {
        let roots = rootPaths(for: kind)
        let names: [String]
        switch kind {
        case .creators: names = studios.map(\.studio)
        case .collections: names = channels.map(\.channel)
        case .galleries: names = galleryModels.map(\.modelName)
        case .comics, .movies: names = []
        }
        var options = roots.map { PendingModuleSubOption(id: $0, label: $0, path: $0) }
        if roots.count == 1, let root = roots.first {
            for name in names where Self.isComponent(name) {
                let path = (root == "/" ? "" : root) + "/" + name
                options.append(PendingModuleSubOption(id: path, label: name, path: path))
            }
        }
        return options
    }
}

struct PendingMatchV2Result {
    let module: PendingModuleKind
    let targetPath: String
    let categoryPath: String
    let categoryName: String
    let authorId: String?
    let authorName: String?
    let matchedAlias: String?
    let source: PendingAssignmentSource
}

enum PendingMatcherV2 {
    private static let fc2Regex = try? NSRegularExpression(pattern: #"(?i)\bFC2[-_\s]?PPV[-_\s]?\d{5,7}\b"#)
    private static let avCodeRegex = try? NSRegularExpression(pattern: #"(?i)\b[A-Z]{2,6}-\d{2,5}\b"#)

    static func buildAuthorEntries(from ctx: PendingV2Context) -> [ModuleAuthorEntry] {
        let creatorsRoot = ctx.rootPath(for: .creators)
        guard !creatorsRoot.isEmpty else { return [] }
        return ctx.creators.compactMap { creator -> ModuleAuthorEntry? in
            let studio = creator.studios.first ?? ""
            guard PendingV2Context.isComponent(creator.name),
                  studio.isEmpty || PendingV2Context.isComponent(studio) else { return nil }
            let catPath = studio.isEmpty ? creatorsRoot : "\(creatorsRoot)/\(studio)"
            let directoryPath = "\(catPath)/【\(creator.name)】"
            return ModuleAuthorEntry(
                id: creator.id,
                canonicalName: creator.name,
                directoryPath: directoryPath,
                categoryPath: catPath,
                aliases: creator.aliases
            )
        }
    }

    static func buildDestinations(from ctx: PendingV2Context) -> [ModuleDestination] {
        var seen = Set<String>()
        var result: [ModuleDestination] = []
        for kind in ctx.availableKinds {
            for option in ctx.subOptions(for: kind) where seen.insert(option.path).inserted {
                result.append(ModuleDestination(cleanName: option.label,
                                                fullDisplayName: "\(kind.label) / \(option.label)",
                                                path: option.path))
            }
        }
        return result
    }

    /// 影片和漫画按模块路径归档，作者、模特与频道使用索引中的名字。
    static func match(
        fileName: String,
        isDirectory: Bool,
        context: PendingV2Context
    ) -> PendingMatchV2Result? {
        let lower = fileName.lowercased()
        let ns = fileName as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        let movieCode = [fc2Regex, avCodeRegex].contains { regex in
            regex?.firstMatch(in: fileName, range: fullRange) != nil
        }
        if movieCode {
            let root = context.rootPath(for: .movies)
            guard !root.isEmpty else { return nil }
            return PendingMatchV2Result(
                module: .movies, targetPath: root, categoryPath: root, categoryName: "影视库",
                authorId: nil, authorName: nil, matchedAlias: nil, source: .matchedModule
            )
        }

        // 2. 创作者库匹配（主名 + 别名）
        let creatorsRoot = context.rootPath(for: .creators)
        if !creatorsRoot.isEmpty {
            // 按名称长度降序，避免短名误伤长名
            let sortedCreators = context.creators.sorted { $0.name.count > $1.name.count }
            for creator in sortedCreators {
                guard PendingV2Context.isComponent(creator.name),
                      creator.studios.first.map(PendingV2Context.isComponent) ?? true else { continue }
                let nameClean = creator.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if nameClean.count >= 2 && lower.contains(nameClean.lowercased()) {
                    let studio = creator.studios.first ?? ""
                    let catPath = studio.isEmpty ? creatorsRoot : "\(creatorsRoot)/\(studio)"
                    let target = "\(catPath)/【\(creator.name)】"
                    return PendingMatchV2Result(
                        module: .creators,
                        targetPath: target,
                        categoryPath: catPath,
                        categoryName: studio.isEmpty ? "创作者" : "创作者 / \(studio)",
                        authorId: creator.id,
                        authorName: creator.name,
                        matchedAlias: nil,
                        source: .matchedAuthor
                    )
                }
                for alias in creator.aliases {
                    let aliasClean = alias.trimmingCharacters(in: .whitespacesAndNewlines)
                    if aliasClean.count >= 2 && lower.contains(aliasClean.lowercased()) {
                        let studio = creator.studios.first ?? ""
                        let catPath = studio.isEmpty ? creatorsRoot : "\(creatorsRoot)/\(studio)"
                        let target = "\(catPath)/【\(creator.name)】"
                        return PendingMatchV2Result(
                            module: .creators,
                            targetPath: target,
                            categoryPath: catPath,
                            categoryName: studio.isEmpty ? "创作者" : "创作者 / \(studio)",
                            authorId: creator.id,
                            authorName: creator.name,
                            matchedAlias: aliasClean,
                            source: .matchedAlias
                        )
                    }
                }
            }
        }

        // 3. 写真图集模特匹配
        let galleriesRoot = context.rootPath(for: .galleries)
        if !galleriesRoot.isEmpty {
            let sortedModels = context.galleryModels.sorted { $0.modelName.count > $1.modelName.count }
            for model in sortedModels where model.modelName.count >= 2 && PendingV2Context.isComponent(model.modelName) {
                if lower.contains(model.modelName.lowercased()) {
                    let target = "\(galleriesRoot)/\(model.modelName)"
                    return PendingMatchV2Result(
                        module: .galleries,
                        targetPath: target,
                        categoryPath: target,
                        categoryName: "写真图集 / \(model.modelName)",
                        authorId: nil,
                        authorName: nil,
                        matchedAlias: nil,
                        source: .matchedModule
                    )
                }
            }
        }

        // 4. 漫画特征匹配
        let comicsRoot = context.rootPath(for: .comics)
        if !comicsRoot.isEmpty {
            let isComicExt = lower.hasSuffix(".cbz") || lower.hasSuffix(".cbr")
            let hasComicKeyword = lower.contains("汉化") || lower.contains("同人志") || lower.contains("单行本") || lower.contains("漫画")
            if isComicExt || hasComicKeyword {
                let target = comicsRoot
                return PendingMatchV2Result(
                    module: .comics,
                    targetPath: target,
                    categoryPath: target,
                    categoryName: "漫画",
                    authorId: nil,
                    authorName: nil,
                    matchedAlias: nil,
                    source: .matchedModule
                )
            }
        }

        // 5. 专题合集频道匹配
        let collectionsRoot = context.rootPath(for: .collections)
        if !collectionsRoot.isEmpty {
            let sortedChannels = context.channels.sorted { $0.channel.count > $1.channel.count }
            for ch in sortedChannels where ch.channel.count >= 2 && PendingV2Context.isComponent(ch.channel) {
                if lower.contains(ch.channel.lowercased()) {
                    let target = "\(collectionsRoot)/\(ch.channel)"
                    return PendingMatchV2Result(
                        module: .collections,
                        targetPath: target,
                        categoryPath: target,
                        categoryName: "专题合集 / \(ch.channel)",
                        authorId: nil,
                        authorName: nil,
                        matchedAlias: nil,
                        source: .matchedModule
                    )
                }
            }
        }

        _ = isDirectory
        return nil
    }
}
