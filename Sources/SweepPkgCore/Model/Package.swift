/// Multiple installed versions of the same package share an ID.
public struct Package: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let version: String
    public let providerID: String
    public let installPath: String?
    public let size: Int64?

    public init(
        name: String, version: String, providerID: String,
        installPath: String? = nil, size: Int64? = nil
    ) {
        self.id = "\(providerID)_\(name)"
        self.name = name
        self.version = version
        self.providerID = providerID
        self.installPath = installPath
        self.size = size
    }
}
