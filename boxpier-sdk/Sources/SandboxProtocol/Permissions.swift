import Foundation

public struct SandboxPermissions: Codable, Equatable, Sendable {
    public var canRead: Bool
    public var canWrite: Bool
    public var canRestore: Bool
    public var allowedRootIDs: [String]?

    public init(
        canRead: Bool = true,
        canWrite: Bool = false,
        canRestore: Bool = false,
        allowedRootIDs: [String]? = nil
    ) {
        self.canRead = canRead
        self.canWrite = canWrite
        self.canRestore = canRestore
        self.allowedRootIDs = allowedRootIDs
    }

    public static let readOnly = SandboxPermissions()

    public static let readWrite = SandboxPermissions(
        canRead: true,
        canWrite: true,
        canRestore: false
    )

    public static let fullAccess = SandboxPermissions(
        canRead: true,
        canWrite: true,
        canRestore: true
    )

    public func allows(rootID: String) -> Bool {
        guard let allowedRootIDs else { return true }
        return allowedRootIDs.contains(rootID)
    }
}
