import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

struct ArtifactRule: Sendable {
    let kind: String
    let displayName: String
    let directories: [String]
    let markers: [String]

    init(_ kind: String, _ displayName: String, _ directories: [String], _ markers: [String]) {
        self.kind = kind
        self.displayName = displayName
        self.directories = directories
        self.markers = markers
    }

    func assessment(marker: String, projectMarkers: Set<String>, days: Int, threshold: Int,
                    complete: Bool) -> (grade: SafetyGrade, reasons: [String]) {
        var reasons = ["Matched \(marker)", "Idle for \(days) days (threshold \(threshold))"]
        var safe = days >= threshold && complete
        if !complete { reasons.append("Some entries could not be inspected") }
        switch kind {
        case "python_venv":
            reasons.append("Virtual environment may contain manually installed dependencies")
            safe = false
        case "node_modules":
            if let lock = ArtifactCatalog.lockfiles.first(where: projectMarkers.contains) {
                reasons.append("Dependencies locked by " + lock)
            } else {
                reasons.append("No dependency lockfile found")
                safe = false
            }
        default: break
        }
        return (safe ? .safe : .caution, reasons)
    }

    func command(path: String, project: String) -> String {
        switch kind {
        case "swift_build": "swift package --package-path " + shellQuote(project) + " clean"
        case "rust_target": "cargo clean --manifest-path " + shellQuote(project + "/Cargo.toml")
        default: "rm -rf " + shellQuote(path)
        }
    }
}

enum ArtifactCatalog {
    static let lockfiles = ["package-lock.json", "pnpm-lock.yaml", "yarn.lock", "bun.lock", "bun.lockb"]
    static let rules = [
        ArtifactRule("swift_build", "Swift build", [".build"], ["Package.swift"]),
        ArtifactRule("rust_target", "Cargo target", ["target"], ["Cargo.toml"]),
        ArtifactRule("maven_target", "Maven target", ["target"], ["pom.xml"]),
        ArtifactRule("node_modules", "Node dependencies", ["node_modules"], ["package.json"]),
        ArtifactRule("js_dist", "JavaScript distribution", ["dist"], ["package.json"]),
        ArtifactRule("nextjs_build", "Next.js build", [".next"], ["package.json"]),
        ArtifactRule("nuxt_build", "Nuxt build", [".nuxt"], ["package.json"]),
        ArtifactRule("vite_cache", "Vite cache", [".vite"], ["package.json", "vite.config.*"]),
        ArtifactRule("project_out", "Project output", ["out"], ["package.json", "Cargo.toml", "Makefile"]),
        ArtifactRule("xcode_derived_data", "Xcode DerivedData", ["DerivedData"], ["*.xcodeproj", "*.xcworkspace"]),
        ArtifactRule("project_build", "Project build", ["build"], ["build.gradle", "build.gradle.kts", "CMakeLists.txt", "*.xcodeproj"]),
        ArtifactRule("python_cache", "Python bytecode", ["__pycache__"], ["*.py"]),
        ArtifactRule("pytest_cache", "pytest cache", [".pytest_cache"], ["pyproject.toml", "pytest.ini", "setup.cfg", "conftest.py"]),
        ArtifactRule("python_venv", "Python virtual environment", [".venv", "venv"], ["pyproject.toml", "requirements.txt", "setup.py"])
    ]
    static let directories = Set(rules.flatMap(\.directories))
    private static let markerPatterns = Set(rules.flatMap(\.markers) + lockfiles)

    private static func matches(_ name: String, _ pattern: String) -> Bool {
        if pattern.hasPrefix("*") { return name.hasSuffix(pattern.dropFirst()) }
        if pattern.hasSuffix("*") { return name.hasPrefix(pattern.dropLast()) }
        return name == pattern
    }

    static func projectMarkers(in project: String, names: [String]) -> Set<String> {
        guard names.contains(where: directories.contains) else { return [] }
        return Set(names.filter { name in
            guard markerPatterns.contains(where: { matches(name, $0) }),
                  let info = fileInfo(project + "/" + name) else { return false }
            let type = info.st_mode & S_IFMT
            return type == S_IFREG || (type == S_IFDIR && (name.hasSuffix(".xcodeproj") || name.hasSuffix(".xcworkspace")))
        })
    }

    static func match(name: String, path: String, markers: Set<String>) -> (ArtifactRule, String)? {
        for rule in rules where rule.directories.contains(name) {
            for pattern in rule.markers {
                if let marker = markers.filter({ matches($0, pattern) }).min() { return (rule, marker) }
            }
            if rule.kind == "python_venv", fileInfo(path + "/pyvenv.cfg").map({ $0.st_mode & S_IFMT }) == S_IFREG {
                return (rule, "pyvenv.cfg")
            }
        }
        return nil
    }

    static func parentMarkers(for path: String) throws -> Set<String> {
        guard directories.contains((path as NSString).lastPathComponent) else { return [] }
        let parent = (path as NSString).deletingLastPathComponent
        return projectMarkers(in: parent, names: try directoryNames(at: parent))
    }
}
