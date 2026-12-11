import Foundation

public enum DiskCategory: String, Codable, CaseIterable, Sendable {
    case package
    case packageCache = "package_cache"
    case aiCache = "ai_cache"
    case aiData = "ai_data"
    case buildArtifact = "build_artifact"
    case gitWorktree = "git_worktree"
    case gitObject = "git_object"
    case general
}

public enum DiskFileKind: String, Codable, Sendable {
    case code, media, archive, document, app, other
    case diskImage = "disk_image"

    public static func classify(name: String) -> Self {
        switch (name as NSString).pathExtension.lowercased() {
        case "swift", "c", "h", "cpp", "hpp", "m", "mm", "rs", "go", "py", "js", "jsx", "ts", "tsx",
             "rb", "java", "kt", "sh", "css", "html", "json", "yaml", "yml", "toml": .code
        case "jpg", "jpeg", "png", "gif", "webp", "heic", "svg", "mp4", "mov", "mkv", "mp3", "wav", "flac": .media
        case "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "zst": .archive
        case "dmg", "iso", "img", "vmdk", "qcow2", "sparseimage", "sparsebundle": .diskImage
        case "md", "txt", "pdf", "rtf", "doc", "docx", "pptx", "xlsx", "csv", "pages": .document
        case "app": .app
        default: .other
        }
    }
}
