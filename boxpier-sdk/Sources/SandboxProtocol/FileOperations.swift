import Foundation

public struct CreateDirectoryRequest: Codable, Equatable {
    public let rootID: String
    public let path: String
    public let createIntermediates: Bool
    public let restore: Bool

    public init(
        rootID: String = "container",
        path: String,
        createIntermediates: Bool = true,
        restore: Bool = false
    ) {
        self.rootID = rootID
        self.path = path
        self.createIntermediates = createIntermediates
        self.restore = restore
    }
}

public struct UploadBeginRequest: Codable, Equatable {
    public let rootID: String
    public let path: String
    public let expectedSize: Int64
    public let sha256: String?
    public let overwrite: Bool
    public let createParentDirectories: Bool
    public let expectedModifiedAt: Double?
    public let expectedSizeBeforeWrite: Int64?
    public let restore: Bool

    public init(
        rootID: String = "container",
        path: String,
        expectedSize: Int64,
        sha256: String? = nil,
        overwrite: Bool = true,
        createParentDirectories: Bool = true,
        expectedModifiedAt: Double? = nil,
        expectedSizeBeforeWrite: Int64? = nil,
        restore: Bool = false
    ) {
        self.rootID = rootID
        self.path = path
        self.expectedSize = expectedSize
        self.sha256 = sha256
        self.overwrite = overwrite
        self.createParentDirectories = createParentDirectories
        self.expectedModifiedAt = expectedModifiedAt
        self.expectedSizeBeforeWrite = expectedSizeBeforeWrite
        self.restore = restore
    }
}

public struct UploadBeginResponse: Codable, Equatable {
    public let uploadID: String
    public let chunkSize: Int

    public init(uploadID: String, chunkSize: Int = SandboxProtocolConstants.maxChunkSize) {
        self.uploadID = uploadID
        self.chunkSize = chunkSize
    }
}

public enum UploadChunkMetadata {
    public static let uploadID = "upload-id"
    public static let offset = "upload-offset"
}

public struct UploadChunkResponse: Codable, Equatable {
    public let receivedBytes: Int64

    public init(receivedBytes: Int64) {
        self.receivedBytes = receivedBytes
    }
}

public struct UploadCommitRequest: Codable, Equatable {
    public let uploadID: String

    public init(uploadID: String) {
        self.uploadID = uploadID
    }
}

public struct UploadCommitResponse: Codable, Equatable {
    public let path: String
    public let size: Int64
    public let sha256: String?

    public init(path: String, size: Int64, sha256: String?) {
        self.path = path
        self.size = size
        self.sha256 = sha256
    }
}

public struct UploadCancelRequest: Codable, Equatable {
    public let uploadID: String

    public init(uploadID: String) {
        self.uploadID = uploadID
    }
}

public struct DatabaseSnapshotRequest: Codable, Equatable {
    public let rootID: String
    public let path: String

    public init(rootID: String = "container", path: String) {
        self.rootID = rootID
        self.path = path
    }
}

public struct DatabaseSnapshotResponse: Codable, Equatable {
    public let rootID: String
    public let snapshotPath: String
    public let size: Int64

    public init(rootID: String, snapshotPath: String, size: Int64) {
        self.rootID = rootID
        self.snapshotPath = snapshotPath
        self.size = size
    }
}

public struct ArchiveRestoreRequest: Codable, Equatable {
    public let rootID: String
    public let archivePath: String
    public let destinationPath: String

    public init(rootID: String = "container", archivePath: String, destinationPath: String) {
        self.rootID = rootID
        self.archivePath = archivePath
        self.destinationPath = destinationPath
    }
}

public struct ArchiveRestoreResponse: Codable, Equatable {
    public let path: String

    public init(path: String) {
        self.path = path
    }
}

public struct DatabaseReleaseRequest: Codable, Equatable {
    public let rootID: String
    public let snapshotPath: String

    public init(rootID: String = "container", snapshotPath: String) {
        self.rootID = rootID
        self.snapshotPath = snapshotPath
    }
}
