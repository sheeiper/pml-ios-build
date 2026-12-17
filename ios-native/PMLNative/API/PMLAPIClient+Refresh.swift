import Foundation

extension PMLAPIClient {
    func enabledModules(kind: String) async throws -> [LibraryModuleInfo] {
        let modules = try await listLibraryModules().filter {
            $0.kind == kind && $0.enabled && !$0.allPaths.isEmpty
        }
        guard !modules.isEmpty else { throw APIError.server("请先启用对应模块并配置目录") }
        return modules
    }

    func scanModules(kind: String) async throws -> ModuleScanTotals {
        var totals = ModuleScanTotals()
        for module in try await enabledModules(kind: kind) {
            let result = try await scanLibraryModule(moduleId: module.id)
            totals.scanned += result.scan.scanned
            totals.added += result.scan.added
            totals.updated += result.scan.updated
            totals.missing += result.scan.missing
            totals.deleted += result.scan.deleted
            totals.entityCount += result.rebuild.entityCount
        }
        return totals
    }

    func checkLibraryModulesForUpdates() async throws -> [ModuleScanSummary] {
        let modules = try await listLibraryModules()
        var results: [ModuleScanSummary] = []
        for module in modules where module.enabled && !module.allPaths.isEmpty {
            try Task.checkCancellation()
            let result = try await scanLibraryModule(moduleId: module.id)
            results.append(result.scan)
        }
        return results
    }
}

struct ModuleScanTotals {
    var scanned: Int64 = 0
    var added: Int64 = 0
    var updated: Int64 = 0
    var missing: Int64 = 0
    var deleted: Int64 = 0
    var entityCount: Int64 = 0
}

extension Array where Element == ModuleScanSummary {
    var refreshNotice: String {
        guard !isEmpty else { return "没有可检查的根目录" }
        let changed = reduce(Int64(0)) { $0 + $1.added + $1.updated + $1.deleted }
        if changed == 0 { return "已检查 CD2：暂无更新" }
        return "资料库已更新 \(changed) 项"
    }
}
