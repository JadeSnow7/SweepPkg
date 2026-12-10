import Foundation

enum StrictJSON {
    struct InvalidSyntax: LocalizedError {
        var errorDescription: String? { "Invalid JSON syntax" }
    }

    // JSONDecoder checks the structure, but may accept trailing commas and skip
    // malformed strings and numbers under unknown keys. Validate their spelling
    // without converting future numeric fields to a fixed-width number type.
    private static let tokens = try! NSRegularExpression(pattern: [
        #"\G(?:"#,
        #"[ \t\r\n]++|[{}\[\]:]|,(?![ \t\r\n]*[}\]])|true|false|null|"#,
        #"-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?(?=[ \t\r\n,}\]]|$)|"#,
        #""(?:[^"\\\x00-\x1F]++|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*+")"#,
    ].joined())

    static func validateTokens(in data: Data) throws {
        guard let text = String(data: data, encoding: encoding(of: data)) else { throw InvalidSyntax() }
        let start = text.unicodeScalars.first == "\u{FEFF}" ? 1 : 0
        let end = text.utf16.count
        var position = start
        tokens.enumerateMatches(in: text, range: NSRange(location: start, length: end - start)) { match, _, _ in
            if let match { position = NSMaxRange(match.range) }
        }
        guard position == end else { throw InvalidSyntax() }
    }

    // Match Foundation's JSON encoding detection for existing UTF-16/32 files.
    private static func encoding(of data: Data) -> String.Encoding {
        let prefix = data.prefix(4)
        if prefix.starts(with: [0, 0]) { return .utf32BigEndian }
        if prefix.starts(with: [0xFF, 0xFE, 0, 0]) || prefix.dropFirst().starts(with: [0, 0, 0]) {
            return .utf32LittleEndian
        }
        if prefix.starts(with: [0xFE, 0xFF]) || prefix.first == 0 { return .utf16BigEndian }
        if prefix.starts(with: [0xFF, 0xFE]) || prefix.dropFirst().first == 0 { return .utf16LittleEndian }
        return .utf8
    }
}
