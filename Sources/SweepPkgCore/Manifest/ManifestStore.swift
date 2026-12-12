import Foundation

public enum ManifestError: LocalizedError {
    case cannotRead(String), cannotWrite(String), invalidDocument(String), unexpectedKind(String), unsupportedSchemaVersion(Int)

    public var errorDescription: String? {
        switch self {
        case .cannotRead(let detail): "Cannot read manifest. Check the file and permissions. \(detail)"
        case .cannotWrite(let detail): "Cannot write manifest. Check the destination and permissions. \(detail)"
        case .invalidDocument(let detail): "Invalid manifest. Check the input or run 'manifest export' again. \(detail)"
        case .unexpectedKind(let kind): "Expected a manifest file created by 'manifest export'. File kind: \(kind)."
        case .unsupportedSchemaVersion(let version): "Unsupported manifest schema \(version). Check the format or upgrade sweep-pkg."
        }
    }
}

public enum ManifestStore {
    public static func save(_ manifest: ManifestDocument, to url: URL) throws {
        try validate(manifest)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try writeJSONAtomically(manifest, to: url)
        } catch { throw ManifestError.cannotWrite("\(url.path): \(error.localizedDescription)") }
    }

    public static func load(from url: URL) throws -> ManifestDocument {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch { throw ManifestError.cannotRead("\(url.path): \(error.localizedDescription)") }
        struct Header: Decodable {
            let schemaVersion: Int
            let kind: String
        }
        do {
            try StrictJSON.validateTokens(in: data)
            let decoder = JSONDecoder()
            let header = try decoder.decode(Header.self, from: data)
            guard (1...SweepPkgSchema.currentVersion).contains(header.schemaVersion) else {
                throw ManifestError.unsupportedSchemaVersion(header.schemaVersion)
            }
            guard header.kind == "manifest" else { throw ManifestError.unexpectedKind(header.kind) }
            let document = try decoder.decode(ManifestDocument.self, from: data)
            try validate(document)
            return document
        } catch let error as ManifestError { throw error }
        catch { throw ManifestError.invalidDocument("\(url.path): \(error.localizedDescription)") }
    }

    private static func validate(_ document: ManifestDocument) throws {
        func validatePath(_ path: String) throws {
            let segments = path.split(separator: "/")
            guard path == "~" || path.hasPrefix("~/") || path.hasPrefix("/"),
                  !segments.contains(".."), !segments.contains("."), !path.contains("//"),
                  path.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.union(.controlCharacters)) == nil else {
                throw ManifestError.invalidDocument("Environment paths must be absolute or home-relative and free of traversal, whitespace and control characters.")
            }
        }
        for env in document.environments { try validatePath(env.path) }
        for package in document.packages {
            if let path = package.environmentPath { try validatePath(path) }
            // Accept native package identifiers, never URLs, filesystem operands, or package-manager options.
            let name = package.name
            let plain = #/[A-Za-z0-9_][A-Za-z0-9_.+\-]*/#
            let validName: Bool
            switch package.provider {
            case "npm":
                validName = name.wholeMatch(of: plain) != nil ||
                    name.wholeMatch(of: #/@[A-Za-z0-9_][A-Za-z0-9_.\-]*\/[A-Za-z0-9_][A-Za-z0-9_.\-]*/#) != nil
            case "homebrew_formula", "homebrew_cask":
                validName = name.wholeMatch(of: #/(?:[A-Za-z0-9_][A-Za-z0-9_.\-]*\/){0,2}[A-Za-z0-9_][A-Za-z0-9_.+@\-]*/#) != nil
            case "pip", "gem", "cargo", "uv_tool": validName = name.wholeMatch(of: plain) != nil
            default: throw ManifestError.invalidDocument("Unknown package provider.")
            }
            guard validName, package.version.wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9._+,!~\-]*/#) != nil else {
                throw ManifestError.invalidDocument("Unsafe package name or version for \(package.provider).")
            }
        }
    }
}
