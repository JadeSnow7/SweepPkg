import Foundation

enum RuntimeClusterLinks {
    static func resolve(results: [PackageScanResult], nodes: [DependencyNode]) -> [String: String] {
        var formulas = [String: [(root: String, node: String)]]()
        for node in nodes where node.providerID == "homebrew_formula" {
            let name = node.name.split(separator: "/").last?.split(separator: "@").first
            guard let name, name.hasPrefix("python") || name.hasPrefix("node"),
                  let path = node.installPath, let root = canonicalPath(path) else { continue }
            formulas[name.hasPrefix("python") ? "pip" : "npm", default: []].append((root, node.id))
        }
        var links = [String: String]()
        for result in results {
            guard let candidates = formulas[result.providerID] else { continue }
            for env in result.environments {
                var paths = [env.executablePath]
                if result.providerID == "npm" {
                    let bin = URL(fileURLWithPath: env.executablePath).deletingLastPathComponent()
                    paths.append(bin.appendingPathComponent("node").path)
                } else if let root = env.rootPath, let home = pythonHome(root: root) {
                    paths.append(home)
                    paths.append(home + "/python3")
                }
                for path in paths {
                    guard let resolved = canonicalPath(path),
                          let match = candidates.first(where: { containsPath($0.root, resolved) }) else { continue }
                    links[GraphCluster.id(result.providerID, env.id)] = match.node
                    break
                }
            }
        }
        return links
    }

    private static func pythonHome(root: String) -> String? {
        let config = URL(fileURLWithPath: root).appendingPathComponent("pyvenv.cfg")
        guard let text = try? String(contentsOf: config, encoding: .utf8) else { return nil }
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "=", maxSplits: 1)
            guard fields.count == 2, fields[0].trimmingCharacters(in: .whitespaces) == "home" else { continue }
            let path = fields[1].trimmingCharacters(in: .whitespaces)
            return path.hasPrefix("/") ? path : nil
        }
        return nil
    }
}
