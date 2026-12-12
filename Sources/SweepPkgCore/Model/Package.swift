/// Multiple installed versions of the same package share an ID.
public struct Package: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let version: String
    public let providerID: String
    public let installPath: String?
    var isDefaultGem = false
    public let size: Int64?
    public let environmentId: String?
    public let environmentLabel: String?
    public let fingerprint: String?
    public let instanceId: String?

    public init(
        name: String, version: String, providerID: String,
        installPath: String? = nil, size: Int64? = nil,
        environmentId: String? = nil, environmentLabel: String? = nil,
        fingerprint: String? = nil, instanceId: String? = nil
    ) {
        self.id = "\(providerID)_\(name)"
        self.name = name
        self.version = version
        self.providerID = providerID
        self.installPath = installPath
        self.size = size
        self.environmentId = environmentId
        self.environmentLabel = environmentLabel
        self.fingerprint = fingerprint
        self.instanceId = instanceId
    }
}
