import Foundation

public struct BackupManifest: Codable, Equatable {
    public static let currentFormatVersion = 1

    public let formatVersion: Int
    public let createdAt: Double
    public let appName: String
    public let bundleIdentifier: String
    public let appVersion: String
    public let roots: [RootInfo]
    public var entries: [BackupEntry]

    public init(
        formatVersion: Int = BackupManifest.currentFormatVersion,
        createdAt: Double = Date().timeIntervalSince1970,
        appName: String,
        bundleIdentifier: String,
        appVersion: String,
        roots: [RootInfo],
        entries: [BackupEntry]
    ) {
        self.formatVersion = formatVersion
        self.createdAt = createdAt
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.appVersion = appVersion
        self.roots = roots
        self.entries = entries
    }
}

public struct BackupEntry: Codable, Equatable {
    public let rootID: String
    public let path: String
    public let isDirectory: Bool
    public let size: Int64
    public let modifiedAt: Double?
    public let sha256: String?

    public init(
        rootID: String,
        path: String,
        isDirectory: Bool,
        size: Int64,
        modifiedAt: Double?,
        sha256: String?
    ) {
        self.rootID = rootID
        self.path = path
        self.isDirectory = isDirectory
        self.size = size
        self.modifiedAt = modifiedAt
        self.sha256 = sha256
    }
}
