import Foundation

public enum CachePlatform: String, Sendable {
    case macos, linux
    #if os(Linux)
    public static let current = Self.linux
    #else
    public static let current = Self.macos
    #endif
}

public enum CacheFilter: String, CaseIterable, Sendable, Encodable {
    case all
    case packageCache = "package_cache"
    case aiCache = "ai_cache"
    case aiData = "ai_data"
}

struct CacheRule: Sendable {
    let name: String
    let ecosystem: String
    let category: DiskCategory
    let path: String
    let suggestedCommand: String

    var safety: SafetyGrade { category == .aiData ? .caution : .safe }
    var reasons: [String] {
        switch category {
        case .aiData: ["Known user data location; review the contents before removal"]
        default: ["Known cache location; the tool can recreate its contents"]
        }
    }
}

struct CacheCatalog {
    let home: String
    let rules: [CacheRule]

    init(homeDirectory: String, platform: CachePlatform) {
        let home = canonicalPath(homeDirectory) ?? URL(fileURLWithPath: homeDirectory).path
        self.home = home
        let mac = platform == .macos
        let caches = mac ? "Library/Caches/" : ".cache/"
        var rules = [CacheRule]()
        func add(_ category: DiskCategory, _ name: String, _ ecosystem: String, _ relative: String, _ command: String? = nil) {
            let path = URL(fileURLWithPath: home).appendingPathComponent(relative).path
            rules.append(.init(name: name, ecosystem: ecosystem, category: category, path: path,
                               suggestedCommand: command ?? "rm -rf " + shellQuote(path)))
        }
        add(.packageCache, "Homebrew Cache", "homebrew", caches + (mac ? "Homebrew" : "homebrew"), "brew cleanup --prune=all")
        add(.packageCache, "npm Cache", "npm", ".npm/_cacache", "npm cache clean --force")
        add(.packageCache, "pnpm Store", "pnpm", mac ? "Library/pnpm/store" : ".local/share/pnpm/store", "pnpm store prune")
        add(.packageCache, "Yarn Cache", "yarn", caches + (mac ? "Yarn" : "yarn"), "yarn cache clean")
        add(.packageCache, "pip Cache", "pip", caches + "pip", "python3 -m pip cache purge")
        add(.packageCache, "uv Cache", "uv", ".cache/uv", "uv cache clean")
        add(.packageCache, "Cargo Registry Cache", "cargo", ".cargo/registry/cache")
        add(.packageCache, "Cargo Registry Src", "cargo", ".cargo/registry/src")
        add(.packageCache, "SwiftPM Cache", "swiftpm", caches + "org.swift.swiftpm")
        add(.packageCache, "Gradle Caches", "gradle", ".gradle/caches")
        if mac {
            add(.packageCache, "Xcode DerivedData", "xcode", "Library/Developer/Xcode/DerivedData")
            add(.packageCache, "CocoaPods Cache", "cocoapods", caches + "CocoaPods", "pod cache clean --all")
            add(.aiCache, "Windsurf Updater", "windsurf", caches + "com.exafunction.windsurf.ShipIt")
            add(.aiCache, "T3 Code Updater", "t3", caches + "t3code-updater")
        }
        add(.aiCache, "Codex Runtimes Cache", "codex", ".cache/codex-runtimes")
        add(.aiCache, "Codex Cache", "codex", ".codex/cache")
        add(.aiCache, "Playwright Browsers", "playwright", caches + "ms-playwright")
        add(.aiCache, "Playwright MCP Cache", "playwright", caches + "ms-playwright-mcp")
        add(.aiCache, "Antigravity Browser Profile", "antigravity", ".gemini/antigravity-browser-profile")
        add(.aiData, "Gemini / Antigravity Tasks", "gemini", ".gemini/tasks")
        add(.aiData, "Antigravity Backup", "antigravity", ".gemini/antigravity-backup")
        add(.aiData, "Codex Sessions", "codex", ".codex/sessions")
        add(.aiData, "Codex Archived Sessions", "codex", ".codex/archived_sessions")
        add(.aiData, "Codex Visualizations", "codex", ".codex/visualizations")
        add(.aiData, "Codex Packages", "codex", ".codex/packages")
        add(.aiData, "Claude Code Projects", "claude", ".claude/projects")
        add(.aiData, "T3 Code Userdata", "t3", ".t3/userdata")
        add(.aiData, "HuggingFace Models", "huggingface", ".cache/huggingface")
        add(.aiData, "Ollama Models", "ollama", ".ollama/models")
        add(.aiData, "LM Studio Models", "lm-studio", ".cache/lm-studio/models")
        self.rules = rules
    }
}
