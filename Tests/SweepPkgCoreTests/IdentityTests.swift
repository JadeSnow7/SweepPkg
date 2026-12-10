import Foundation
import Testing
@testable import SweepPkgCore
#if canImport(CryptoKit)
import CryptoKit
#endif

struct IdentityTests {
    @Test func sha256KnownAnswers() {
        // The first four are the standard empty, short, 448-bit, and 896-bit SHA-256 vectors.
        let vectors = [
            ("", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
            ("abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
            ("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
             "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"),
            ("abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmno"
                + "ijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu",
             "cf5b16a778af8380036ce59e7b0492370b249b11e8f07a51afac45037afee9d1"),
            ("冰箱📦", "3a317dd3c972efb65c959b17bfe25f11ca5feadd81acd4e6bfbecb8a1a9ecbc7"),
        ]
        for (input, expected) in vectors {
            let data = Data(input.utf8)
            let digest = PureSwiftSHA256.hash(data)
            #expect(digest.map { String(format: "%02x", $0) }.joined() == expected)
            #expect(SHA256Hasher.hash(data) == digest)
            #expect(SHA256Hasher.hexPrefix(input, byteCount: 8) == String(expected.prefix(16)))
        }
    }

    #if canImport(CryptoKit)
    @Test func sha256MatchesCryptoKitAtBlockAndPaddingBoundaries() {
        for count in [0, 1, 55, 56, 63, 64, 65, 119, 120, 127, 128, 256, 4096] {
            let bytes = Data((0..<count).map { UInt8(truncatingIfNeeded: $0) })
            #expect(PureSwiftSHA256.hash(bytes) == Array(CryptoKit.SHA256.hash(data: bytes)))
        }
    }
    #endif

    @Test func portablePathsUseWholeLeadingComponentsAndRoundTrip() {
        let normalizer = PathNormalizer(homeDir: "/Users//me/", brewPrefix: "/Users/me/tmp/../brew/")
        let paths = [
            ("/Users/me", "$HOME", "/Users/me"),
            ("/Users/me/brew/", "$HOMEBREW_PREFIX", "/Users/me/brew"),
            ("/Users/me/./brew//Cellar/pkg/../pkg/", "$HOMEBREW_PREFIX/Cellar/pkg", "/Users/me/brew/Cellar/pkg"),
            ("/Users/me/brewery", "$HOME/brewery", "/Users/me/brewery"),
            ("/Users/me2/foo", "/Users/me2/foo", "/Users/me2/foo"),
            ("/else/Users/me", "/else/Users/me", "/else/Users/me"),
            ("/Users/me/../other", "/Users/other", "/Users/other"),
            ("//../../", "/", "/"),
        ]
        for (input, tokenized, absolute) in paths {
            let portable = PortablePath(input, normalizer: normalizer)
            #expect(portable == PortablePath(normalized: tokenized))
            #expect(portable.resolve(with: normalizer) == absolute)
        }
        for literal in ["$HOME2/foo", "$HOMEBREW_PREFIXED", "/tmp/$HOME/foo"] {
            #expect(normalizer.resolve(literal) == literal)
        }
        #expect(normalizer.resolve("$HOME/$HOMEBREW_PREFIX") == "/Users/me/$HOMEBREW_PREFIX")
        #expect(PathNormalizer(homeDir: "").resolve("$HOME/bin") == "$HOME/bin")
    }

    @Test func longestPrefixWinsEvenWhenHomeIsNestedInBrew() {
        let normalizer = PathNormalizer(homeDir: "/opt/users/me", brewPrefix: "/opt")
        #expect(normalizer.normalize("/opt/users/me/a") == "$HOME/a")
        #expect(normalizer.normalize("/opt/users/me2/a") == "$HOMEBREW_PREFIX/users/me2/a")
        let root = PathNormalizer(homeDir: "/", brewPrefix: "/opt")
        #expect(root.normalize("/") == "$HOME")
        #expect(root.normalize("/bin") == "$HOME/bin")
        #expect(root.resolve("$HOME/bin") == "/bin")
        #expect(root.normalize("/opt/tool") == "$HOMEBREW_PREFIX/tool")
    }

    @Test func fingerprintsAndEnvironmentIDsUseKnownDigestPrefixes() {
        let path = PortablePath(normalized: "$HOME/proj/.venv")
        let context = FingerprintContext(portablePath: path, arch: "arm64")
        #expect(context.computeFingerprint() == "2b6829ab095c90e6")
        #expect(FingerprintContext(portablePath: path).arch == HostInfo.current().arch)
        #expect(PackageIdentity.computeFingerprint(normalizedPath: path.normalized, arch: "arm64") == context.computeFingerprint())
        #expect(PackageIdentity.computeFingerprint(normalizedPath: "$HOME/other/.venv", arch: "arm64") != context.computeFingerprint())
        #expect(FingerprintContext(portablePath: path, arch: "x86_64").computeFingerprint() != context.computeFingerprint())
        #expect(EnvironmentID.make(kind: .venv, normalizedRootPath: path.normalized, arch: "arm64") == "venv:2b6829ab")
    }

    @Test func npmScopeAndCanonicalIdentity() {
        let npm = PackageIdentity.make(
            providerID: "npm", name: "@types/node", version: "22.1", normalizedPath: "$HOME/proj/.venv", arch: "arm64"
        )
        #expect(npm.scope == "@types" && npm.name == "node")
        #expect(npm.logicalKey == "npm::%40types::node::22.1")
        #expect(npm.canonicalKey == "npm::%40types::node::22.1#2b6829ab095c90e6")
        #expect(PackageRef(from: npm).key == "npm::@types/node")
        let plain = PackageIdentity.make(providerID: "npm", name: "node", version: "22", normalizedPath: "/", arch: "arm64")
        #expect(plain.scope == nil && plain.logicalKey == "npm::::node::22")
        let pip = PackageIdentity.make(providerID: "pip", name: "@types/node", version: "1", normalizedPath: "/", arch: "arm64")
        #expect(pip.scope == nil && pip.name == "@types/node")
        #expect(pip.logicalKey == "pip::::%40types%2Fnode::1")
    }

    @Test func identityFieldsEscapeBytesAndKeepDelimitersUnambiguous() {
        let identity = PackageIdentity(
            ecosystemId: "x::y", scope: "a#b", name: "Az0-_.@/:% 空", version: .exact("1+a::#")
        )
        #expect(identity.logicalKey == "x%3A%3Ay::a%23b::Az0-_.%40%2F%3A%25%20%E7%A9%BA::1%2Ba%3A%3A%23")
        #expect(identity.canonicalKey == identity.logicalKey)
        let literal = PackageIdentity(ecosystemId: "pip", name: "%23", version: .unknown)
        #expect(literal.logicalKey == "pip::::%2523::unknown")
    }

    @Test func identityPreservesBaselineCodableRepresentation() throws {
        let json = Data(#"{"ecosystem":"npm","scope":"@types","name":"node","version":"unknown","fingerprint":"abc"}"#.utf8)
        let identity = try JSONDecoder().decode(PackageIdentity.self, from: json)
        #expect(identity.version == .unknown && !identity.version.isKnown)
        let encoded = try JSONEncoder().encode(identity)
        #expect(try JSONDecoder().decode(PackageIdentity.self, from: encoded) == identity)
        #expect(ResolvedVersion.exact("1").isKnown)
    }

    @Test func ecosystemsMatchProvidersAndSupportDynamicRegistration() async {
        struct Extra: EcosystemDescriptor {
            static let identifier = "extra"
            static let displayName = "Extra"
            static let iconName = "star"
        }
        let registry = EcosystemRegistry()
        let ids = ["cargo", "gem", "homebrew_cask", "homebrew_formula", "npm", "pip", "uv_tool"]
        #expect(await registry.allIds == ids)
        for provider in await PackageScanner().providersSnapshot() {
            #expect(await registry.displayName(for: provider.id) == provider.displayName)
            #expect(await registry.iconName(for: provider.id) == provider.iconName)
        }
        #expect(await registry.displayName(for: "cargo") == "Cargo (Rust)")
        #expect(await registry.displayName(for: "uv_tool") == "uv Tools")
        #expect(await registry.iconName(for: "cargo") == "shippingbox.fill")
        #expect(await registry.iconName(for: "uv_tool") == "bolt.fill")
        #expect(await registry.descriptor(for: Extra.identifier) == nil)
        await registry.register(Extra.self)
        #expect(await registry.descriptor(for: "extra") == Extra.self)
        #expect(await registry.displayName(for: "extra") == "Extra")
        #expect(await registry.iconName(for: "extra") == "star")
    }

    @Test func scanOptionsForwardToLegacyProviderAndPreserveModelDefaults() async {
        let options = ScanOptions()
        #expect(options == ScanOptions(includeMultipleEnvironments: true, extraEnvironmentPaths: [],
                                       workingDirectory: FileManager.default.currentDirectoryPath))
        let provider: any PackageProvider = PipProvider(toolFinder: { _ in nil })
        let result = await provider.scan(options: options)
        #expect(result.status == .notInstalled && result.environments.isEmpty)
        let package = Package(name: "pkg", version: "1", providerID: provider.id)
        #expect(package.id == "pip_pkg" && package.environmentId == nil && package.environmentLabel == nil)
        #expect(package.instanceId == nil && package.fingerprint == nil)
    }
}
