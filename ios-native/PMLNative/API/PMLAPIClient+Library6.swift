import Foundation

struct SourceDirectoryListing: Decodable {
    let path: String
    let directories: [String]
}

struct AlistMappingCheck: Decodable {
    let ok: Bool
    let message: String
    let cd2Count: Int
    let alistCount: Int
    let matched: Int
    let missingInAlist: [String]
    let missingInCd2: [String]
}

extension PMLAPIClient {
    func listSourceDirectories(path: String) async throws -> SourceDirectoryListing {
        try await command("list_source_directories", arguments: ["path": path])
    }

    func listAlistDirectories(path: String) async throws -> SourceDirectoryListing {
        try await command("list_alist_directories", arguments: ["path": path])
    }

    func validateAlistMapping(cd2Path: String, alistPath: String) async throws -> AlistMappingCheck {
        try await command(
            "validate_alist_mapping",
            arguments: ["cd2Path": cd2Path, "alistPath": alistPath]
        )
    }
}
