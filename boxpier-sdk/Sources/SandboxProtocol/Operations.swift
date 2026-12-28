import Foundation

public struct HelloRequest: Codable, Equatable {
    public let clientName: String
    public let clientVersion: String

    public init(clientName: String, clientVersion: String) {
        self.clientName = clientName
        self.clientVersion = clientVersion
    }
}

public struct RootInfo: Codable, Equatable {
    public let id: String
    public let displayName: String

    public init(id: String, displayName: String) {
        self.id = id
        self.displayName = displayName
    }
}

public struct HelloResponse: Codable, Equatable {
    public let protocolVersion: UInt32
    public let sdkVersion: String
    public let appName: String
    public let bundleIdentifier: String
    public let appVersion: String
    public let buildNumber: String
    public let platform: String
    public let systemVersion: String
    public let roots: [RootInfo]
    public let requiresAuthentication: Bool

    public init(
        protocolVersion: UInt32 = SandboxProtocolConstants.version,
        sdkVersion: String = "0.4.0",
        appName: String,
        bundleIdentifier: String,
        appVersion: String,
        buildNumber: String,
        platform: String,
        systemVersion: String,
        roots: [RootInfo],
        requiresAuthentication: Bool = true
    ) {
        self.protocolVersion = protocolVersion
        self.sdkVersion = sdkVersion
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.appVersion = appVersion
        self.buildNumber = buildNumber
        self.platform = platform
        self.systemVersion = systemVersion
        self.roots = roots
        self.requiresAuthentication = requiresAuthentication
    }
}

public struct AuthRequest: Codable, Equatable {
    public let token: String
    public let clientName: String
    public let clientVersion: String

    public init(
        token: String,
        clientName: String = "BoxPier",
        clientVersion: String = "0.4.0"
    ) {
        self.token = token
        self.clientName = clientName
        self.clientVersion = clientVersion
    }
}

public struct AuthResponse: Codable, Equatable {
    public let authenticated: Bool
    public let sessionID: String
    public let permissions: SandboxPermissions

    public init(
        authenticated: Bool = true,
        sessionID: String,
        permissions: SandboxPermissions = .readOnly
    ) {
        self.authenticated = authenticated
        self.sessionID = sessionID
        self.permissions = permissions
    }
}

public struct ListRequest: Codable, Equatable {
    public let rootID: String
    public let path: String
    public let offset: Int
    public let limit: Int

    public init(
        rootID: String = "container",
        path: String = "",
        offset: Int = 0,
        limit: Int = SandboxProtocolConstants.defaultListLimit
    ) {
        self.rootID = rootID
        self.path = path
        self.offset = offset
        self.limit = limit
    }
}

public struct FileEntry: Codable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let path: String
    public let isDirectory: Bool
    public let isSymlink: Bool
    public let size: Int64
    public let modifiedAt: Double?

    public init(
        name: String,
        path: String,
        isDirectory: Bool,
        isSymlink: Bool,
        size: Int64,
        modifiedAt: Double?
    ) {
        self.id = path.isEmpty ? name : path
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.isSymlink = isSymlink
        self.size = size
        self.modifiedAt = modifiedAt
    }
}

public struct ListResponse: Codable, Equatable {
    public let rootID: String
    public let path: String
    public let entries: [FileEntry]
    public let totalCount: Int
    public let offset: Int
    public let limit: Int

    public init(
        rootID: String,
        path: String,
        entries: [FileEntry],
        totalCount: Int,
        offset: Int,
        limit: Int
    ) {
        self.rootID = rootID
        self.path = path
        self.entries = entries
        self.totalCount = totalCount
        self.offset = offset
        self.limit = limit
    }
}

public struct ReadRequest: Codable, Equatable {
    public let rootID: String
    public let path: String
    public let offset: Int64
    public let length: Int

    public init(
        rootID: String = "container",
        path: String,
        offset: Int64 = 0,
        length: Int = SandboxProtocolConstants.maxChunkSize
    ) {
        self.rootID = rootID
        self.path = path
        self.offset = offset
        self.length = length
    }
}

public enum ReadMetadataKey {
    public static let offset = "offset"
    public static let totalSize = "total-size"
    public static let eof = "eof"
}
