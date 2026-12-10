public protocol EcosystemDescriptor: Sendable {
    static var identifier: String { get }
    static var displayName: String { get }
    static var iconName: String { get }
}

public struct HomebrewFormulaEcosystem: EcosystemDescriptor {
    public static let identifier = "homebrew_formula"
    public static let displayName = "Homebrew Formulae"
    public static let iconName = "mug.fill"
}

public struct HomebrewCaskEcosystem: EcosystemDescriptor {
    public static let identifier = "homebrew_cask"
    public static let displayName = "Homebrew Casks"
    public static let iconName = "macwindow"
}

public struct NpmEcosystem: EcosystemDescriptor {
    public static let identifier = "npm"
    public static let displayName = "npm Global"
    public static let iconName = "shippingbox.fill"
}

public struct PipEcosystem: EcosystemDescriptor {
    public static let identifier = "pip"
    public static let displayName = "pip (Python)"
    public static let iconName = "cube.box.fill"
}

public struct GemEcosystem: EcosystemDescriptor {
    public static let identifier = "gem"
    public static let displayName = "Ruby Gems"
    public static let iconName = "diamond.fill"
}

public struct CargoEcosystem: EcosystemDescriptor {
    public static let identifier = "cargo"
    public static let displayName = "Cargo (Rust)"
    public static let iconName = "shippingbox.fill"
}

public struct UVToolEcosystem: EcosystemDescriptor {
    public static let identifier = "uv_tool"
    public static let displayName = "uv Tools"
    public static let iconName = "bolt.fill"
}

public actor EcosystemRegistry {
    public static let shared = EcosystemRegistry()

    private var descriptors: [String: any EcosystemDescriptor.Type]

    public init() {
        let builtins: [any EcosystemDescriptor.Type] = [
            HomebrewFormulaEcosystem.self, HomebrewCaskEcosystem.self, NpmEcosystem.self, PipEcosystem.self,
            GemEcosystem.self, CargoEcosystem.self, UVToolEcosystem.self,
        ]
        descriptors = Dictionary(uniqueKeysWithValues: builtins.map { ($0.identifier, $0) })
    }

    public func register<T: EcosystemDescriptor>(_ descriptor: T.Type) {
        descriptors[descriptor.identifier] = descriptor
    }

    public func descriptor(for id: String) -> (any EcosystemDescriptor.Type)? {
        descriptors[id]
    }

    public func displayName(for id: String) -> String {
        descriptor(for: id)?.displayName ?? id
    }

    public func iconName(for id: String) -> String {
        descriptor(for: id)?.iconName ?? "shippingbox"
    }

    public var allIds: [String] { descriptors.keys.sorted() }
}
