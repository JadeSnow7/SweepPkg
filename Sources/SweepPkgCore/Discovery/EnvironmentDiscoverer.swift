import Foundation

public struct DiscoveredEnvironment: Sendable, Equatable {
    public let id: String
    public let label: String
    public let kind: EnvironmentKind
    public let executablePath: String
    public let rootPath: String
    public let isActive: Bool
    let arch: String
    let homeDir: String
    private let brewPrefix: String?

    var normalizer: PathNormalizer { PathNormalizer(homeDir: homeDir, brewPrefix: brewPrefix) }

    public init(
        label: String, kind: EnvironmentKind, executablePath: String, rootPath: String, isActive: Bool,
        homeDir: String = NSHomeDirectory(), arch: String = HostInfo.current().arch, brewPrefix: String? = nil,
        identityPath: String? = nil
    ) {
        self.label = label
        self.kind = kind
        self.executablePath = executablePath
        self.rootPath = rootPath
        self.isActive = isActive
        self.homeDir = homeDir
        self.arch = arch
        self.brewPrefix = brewPrefix
        let normalizer = PathNormalizer(homeDir: homeDir, brewPrefix: brewPrefix)
        id = EnvironmentID.make(kind: kind, normalizedRootPath: normalizer.normalize(identityPath ?? rootPath), arch: arch)
    }
}

public protocol EnvironmentDiscovering: Sendable {
    var primaryExecutablePath: String? { get }
    func discover(options: ScanOptions) -> [DiscoveredEnvironment]
}

private func prefix(of executable: URL) -> URL {
    let directory = executable.deletingLastPathComponent()
    return directory.lastPathComponent == "bin" ? directory.deletingLastPathComponent() : directory
}

struct SingleEnvironmentDiscoverer: EnvironmentDiscovering {
    let tool: String
    let toolFinder: @Sendable (String) -> URL?
    var rootPath: String? = nil

    var primaryExecutablePath: String? { toolFinder(tool)?.path }

    func discover(options: ScanOptions) -> [DiscoveredEnvironment] {
        guard let executable = toolFinder(tool) else { return [] }
        let root = rootPath ?? prefix(of: executable).path
        let kind: EnvironmentKind = tool == "brew" ? .homebrew : .default
        return [DiscoveredEnvironment(
            label: kind.rawValue, kind: kind, executablePath: executable.path, rootPath: root, isActive: true,
            brewPrefix: kind == .homebrew ? root : nil
        )]
    }
}

private func directory(_ path: String) -> URL { URL(fileURLWithPath: path, isDirectory: true) }

private func installationDirectory(_ override: String?, default path: String) -> URL {
    guard let override, !override.isEmpty else { return directory(path) }
    return directory(override)
}

private func children(of directory: URL) -> [URL] {
    // An absent or unreadable optional installation directory contributes no candidates.
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    return names.sorted().map { directory.appendingPathComponent($0) }
}

private struct VersionDirectory {
    let directory: URL
    let kind: EnvironmentKind
    var installSubdirectory: String? = nil

    func executables(named tool: String) -> [URL] {
        children(of: directory).map { version in
            let installation = installSubdirectory.map { version.appendingPathComponent($0) } ?? version
            return installation.appendingPathComponent("bin/\(tool)")
        }
    }

    func version(at prefix: URL) -> String? {
        let version = installSubdirectory == nil ? prefix : prefix.deletingLastPathComponent()
        if let installSubdirectory, prefix.lastPathComponent != installSubdirectory { return nil }
        guard version.deletingLastPathComponent().path == directory.path else { return nil }
        return version.lastPathComponent
    }
}

private func description(
    prefix: URL, resolvedRoot: URL, versions: [VersionDirectory], venv: Bool = false, conda: Bool = false
) -> (EnvironmentKind, String) {
    let name = resolvedRoot.lastPathComponent
    if conda {
        let named = resolvedRoot.deletingLastPathComponent().lastPathComponent == "envs"
        return (.conda, named ? "conda \(name)" : "conda base")
    }
    if venv {
        let parent = resolvedRoot.deletingLastPathComponent().lastPathComponent
        return (.venv, "venv (\(parent)/\(name))")
    }
    for source in versions {
        if let version = source.version(at: prefix) ?? source.version(at: resolvedRoot) {
            // uv names its install directories cpython-3.12.3-<platform>-<arch>-<abi>.
            let parts = version.split(separator: "-")
            let label = source.kind == .uv && parts.count > 1 ? String(parts[1]) : version
            return (source.kind, "\(source.kind.rawValue) \(label)")
        }
    }
    if [prefix.path, resolvedRoot.path].contains(where: {
        $0 == "/opt/homebrew" || $0.hasPrefix("/opt/homebrew/") || $0.hasPrefix("/usr/local/Cellar/")
    }) { return (.homebrew, "homebrew") }
    if prefix.path == "/usr" || prefix.path == "/" { return (.system, "system") }
    return (.custom, "custom (\(name))")
}

private func isVersionedPython(_ name: String) -> Bool {
    let minor = name.dropFirst("python3.".count)
    return name.hasPrefix("python3.") && !minor.isEmpty && minor.utf8.allSatisfy { (48...57).contains($0) }
}

public struct PythonEnvironmentDiscoverer: EnvironmentDiscovering {
    private let environment: [String: String]
    private let homeDir: String
    private let arch: String
    private let searchPaths: [String]
    private let systemCondaBase: String?

    public init(
        environment: [String: String] = ProcessInfo.processInfo.environment, homeDir: String = NSHomeDirectory(),
        arch: String = HostInfo.current().arch, searchPaths: [String] = ToolLocator.searchPaths,
        systemCondaBase: String? = "/opt/homebrew/Caskroom/miniconda/base"
    ) {
        self.environment = environment
        self.homeDir = homeDir
        self.arch = arch
        self.searchPaths = searchPaths
        self.systemCondaBase = systemCondaBase
    }

    public var primaryExecutablePath: String? {
        ToolLocator.find("python3", environment: environment, searchPaths: searchPaths)?.path
    }

    public func discover(options: ScanOptions) -> [DiscoveredEnvironment] {
        let home = directory(homeDir)
        let pyenvRoot = installationDirectory(environment["PYENV_ROOT"], default: homeDir + "/.pyenv")
        let uvRoot = installationDirectory(environment["UV_PYTHON_INSTALL_DIR"], default: homeDir + "/.local/share/uv/python")
        let managed = [
            VersionDirectory(directory: pyenvRoot.appendingPathComponent("versions"), kind: .pyenv),
            VersionDirectory(directory: uvRoot, kind: .uv),
        ]
        let otherManagers = [
            VersionDirectory(directory: home.appendingPathComponent(".local/share/mise/installs/python"), kind: .mise),
            VersionDirectory(directory: home.appendingPathComponent(".asdf/installs/python"), kind: .asdf),
        ]
        let versions = managed + otherManagers
        var condaRoots = ["miniconda3", "anaconda3", "miniforge3", "mambaforge"].map { home.appendingPathComponent($0) }
        if let systemCondaBase { condaRoots.append(directory(systemCondaBase)) }
        var found: [DiscoveredEnvironment] = []
        var seen = Set<String>()

        func add(_ executable: URL, active: Bool = false, conda: Bool = false) {
            guard ToolLocator.isExecutableFile(executable.path) else { return }
            let virtualRoot = executable.deletingLastPathComponent().deletingLastPathComponent()
            let isVenv = FileManager.default.fileExists(atPath: virtualRoot.appendingPathComponent("pyvenv.cfg").path)
            let install = isVenv ? virtualRoot : prefix(of: executable)
            // A venv's bin/python3 commonly points outside its environment to a shared interpreter.
            let key = (isVenv ? install : executable).resolvingSymlinksInPath()
            guard seen.insert(key.path).inserted else { return }
            let root = isVenv ? key : prefix(of: key)
            let isConda = FileManager.default.fileExists(atPath: install.appendingPathComponent("conda-meta").path)
                || (!isVenv && (conda || condaRoots.contains { base in
                    install.path == base.path || install.deletingLastPathComponent().path == base.appendingPathComponent("envs").path
                }))
            let (kind, baseLabel) = description(prefix: install, resolvedRoot: root, versions: versions, venv: isVenv, conda: isConda)
            let name = isVersionedPython(key.lastPathComponent) ? key.lastPathComponent : executable.lastPathComponent
            let label = [.system, .homebrew, .custom].contains(kind) && isVersionedPython(name)
                ? "\(baseLabel) (\(name))" : baseLabel
            found.append(DiscoveredEnvironment(
                label: label, kind: kind, executablePath: executable.path, rootPath: root.path,
                isActive: active, homeDir: homeDir, arch: arch, identityPath: isVenv ? root.path : key.path
            ))
        }
        if !options.onlyExplicitEnvironments {
            if options.includeMultipleEnvironments {
                for variable in ["VIRTUAL_ENV", "CONDA_PREFIX"] {
                    if let value = environment[variable], !value.isEmpty {
                        add(directory(value).appendingPathComponent("bin/python3"), active: true, conda: variable == "CONDA_PREFIX")
                    }
                }
            }
            let active = options.includeMultipleEnvironments
                ? ToolLocator.find("python3", environment: environment, searchPaths: [])?.path : primaryExecutablePath
            if let active { add(URL(fileURLWithPath: active), active: true) }
            guard options.includeMultipleEnvironments else { return found }
        }

        let workingDirectory = directory(options.workingDirectory)
        for path in options.extraEnvironmentPaths {
            let location = URL(fileURLWithPath: path, relativeTo: workingDirectory).absoluteURL
            if location.lastPathComponent == "python3" || isVersionedPython(location.lastPathComponent) { add(location) }
            for suffix in ["bin/python3", ".venv/bin/python3", "venv/bin/python3"] {
                add(location.appendingPathComponent(suffix))
            }
        }
        if options.onlyExplicitEnvironments { return found }
        for suffix in [".venv/bin/python3", "venv/bin/python3"] { add(workingDirectory.appendingPathComponent(suffix)) }
        for path in searchPaths {
            for file in children(of: directory(path)) {
                let name = file.lastPathComponent
                if name == "python3" || isVersionedPython(name) {
                    add(file)
                }
            }
        }
        for source in managed {
            for file in source.executables(named: "python3") { add(file) }
        }
        for base in condaRoots {
            add(base.appendingPathComponent("bin/python3"), conda: true)
            for env in children(of: base.appendingPathComponent("envs")) {
                add(env.appendingPathComponent("bin/python3"), conda: true)
            }
        }
        for source in otherManagers {
            for file in source.executables(named: "python3") { add(file) }
        }
        for path in [".local/share/virtualenvs", ".virtualenvs", "Library/Caches/pypoetry/virtualenvs", ".cache/pypoetry/virtualenvs"] {
            for env in children(of: home.appendingPathComponent(path)) { add(env.appendingPathComponent("bin/python3")) }
        }
        return found
    }
}

public struct NodeEnvironmentDiscoverer: EnvironmentDiscovering {
    private let environment: [String: String]
    private let homeDir: String
    private let arch: String
    private let searchPaths: [String]?

    public init(
        environment: [String: String] = ProcessInfo.processInfo.environment, homeDir: String = NSHomeDirectory(),
        arch: String = HostInfo.current().arch, searchPaths: [String]? = nil
    ) {
        self.environment = environment
        self.homeDir = homeDir
        self.arch = arch
        self.searchPaths = searchPaths
    }

    public var primaryExecutablePath: String? {
        ToolLocator.find("npm", environment: environment, searchPaths: searchPaths ?? ToolLocator.searchPaths)?.path
    }

    public func discover(options: ScanOptions) -> [DiscoveredEnvironment] {
        let home = directory(homeDir)
        let nvm = installationDirectory(environment["NVM_DIR"], default: homeDir + "/.nvm")
        let fnm = installationDirectory(environment["FNM_DIR"], default: homeDir + "/.local/share/fnm")
        let macFnm = home.appendingPathComponent("Library/Application Support/fnm")
        let volta = installationDirectory(environment["VOLTA_HOME"], default: homeDir + "/.volta")
        let versions = [
            VersionDirectory(directory: nvm.appendingPathComponent("versions/node"), kind: .nvm),
            VersionDirectory(directory: fnm.appendingPathComponent("node-versions"), kind: .fnm, installSubdirectory: "installation"),
            VersionDirectory(directory: macFnm.appendingPathComponent("node-versions"), kind: .fnm, installSubdirectory: "installation"),
            VersionDirectory(directory: volta.appendingPathComponent("tools/image/node"), kind: .volta),
            VersionDirectory(directory: home.appendingPathComponent(".local/share/mise/installs/node"), kind: .mise),
            VersionDirectory(directory: home.appendingPathComponent(".asdf/installs/nodejs"), kind: .asdf),
        ]
        var found: [DiscoveredEnvironment] = []
        var seen = Set<String>()
        func add(_ executable: URL, active: Bool = false) {
            guard ToolLocator.isExecutableFile(executable.path),
                seen.insert(executable.resolvingSymlinksInPath().path).inserted else { return }
            let install = prefix(of: executable)
            let root = install.resolvingSymlinksInPath()
            let (kind, label) = description(prefix: install, resolvedRoot: root, versions: versions)
            found.append(DiscoveredEnvironment(
                label: label, kind: kind, executablePath: executable.path, rootPath: root.path,
                isActive: active, homeDir: homeDir, arch: arch
            ))
        }
        if !options.onlyExplicitEnvironments {
            let active = options.includeMultipleEnvironments
                ? ToolLocator.find("npm", environment: environment, searchPaths: [])?.path : primaryExecutablePath
            if let active { add(URL(fileURLWithPath: active), active: true) }
            guard options.includeMultipleEnvironments else { return found }
        }
        for path in options.extraEnvironmentPaths {
            let location = URL(fileURLWithPath: path, relativeTo: directory(options.workingDirectory)).absoluteURL
            if location.lastPathComponent == "npm" { add(location) }
            add(location.appendingPathComponent("bin/npm"))
        }
        if options.onlyExplicitEnvironments { return found }
        for source in versions {
            for file in source.executables(named: "npm") { add(file) }
        }
        for path in searchPaths ?? ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] {
            add(directory(path).appendingPathComponent("npm"))
        }
        return found
    }
}
