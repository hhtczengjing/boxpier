import Foundation
import SandboxProtocol

final class SandboxServerSession {
    let id = UUID().uuidString
    var isAuthenticated = false
    var failedAuthenticationAttempts = 0
    var permissions: SandboxPermissions?
}

struct SandboxBrokerResult {
    let body: Data
    let metadata: [String: String]?
}

final class SandboxRequestBroker {
    private let token: String
    private let permissions: SandboxPermissions
    private let fileSystem: SandboxFileSystem
    private let uploads: SandboxUploadManager
    private let archiveRestore: ArchiveRestoreManager

    init(token: String, permissions: SandboxPermissions, fileSystem: SandboxFileSystem) {
        self.token = token
        self.permissions = permissions
        self.fileSystem = fileSystem
        self.uploads = SandboxUploadManager(fileSystem: fileSystem)
        self.archiveRestore = ArchiveRestoreManager(fileSystem: fileSystem)
    }

    func handle(message: WireFrame, session: SandboxServerSession) throws -> SandboxBrokerResult {
        let header = message.header
        guard header.protocolVersion == SandboxProtocolConstants.version else {
            throw SandboxError(code: "unsupported_protocol", message: "Unsupported protocol version")
        }
        guard header.kind == .request else {
            throw SandboxError(code: "invalid_message_kind", message: "Expected a request frame")
        }
        guard let operation = WireOperation(rawValue: header.operation) else {
            throw SandboxError(code: "unknown_operation", message: "Unknown operation")
        }

        switch operation {
        case .hello:
            _ = try SandboxJSON.decoder.decode(HelloRequest.self, from: message.body)
            let bundle = Bundle.main
            let allowedRoots = fileSystem.rootInfos.filter { permissions.allows(rootID: $0.id) }
            let response = HelloResponse(
                appName: bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                    ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
                    ?? "Unknown App",
                bundleIdentifier: bundle.bundleIdentifier ?? "unknown",
                appVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
                buildNumber: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0",
                platform: platformName,
                systemVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                roots: allowedRoots,
                requiresAuthentication: true
            )
            return SandboxBrokerResult(
                body: try SandboxJSON.encoder.encode(response),
                metadata: nil
            )

        case .auth:
            let request = try SandboxJSON.decoder.decode(AuthRequest.self, from: message.body)
            guard tokensEqual(request.token, token) else {
                session.failedAuthenticationAttempts += 1
                throw SandboxError(code: "unauthorized", message: "Pairing token is invalid")
            }
            session.isAuthenticated = true
            session.failedAuthenticationAttempts = 0
            session.permissions = permissions
            let response = AuthResponse(
                sessionID: session.id,
                permissions: permissions
            )
            return SandboxBrokerResult(
                body: try SandboxJSON.encoder.encode(response),
                metadata: nil
            )

        case .list:
            let request = try SandboxJSON.decoder.decode(ListRequest.self, from: message.body)
            try requireReadAccess(session: session, rootID: request.rootID)
            let response = try fileSystem.list(request)
            return SandboxBrokerResult(
                body: try SandboxJSON.encoder.encode(response),
                metadata: nil
            )

        case .read:
            let request = try SandboxJSON.decoder.decode(ReadRequest.self, from: message.body)
            try requireReadAccess(session: session, rootID: request.rootID)
            let result = try fileSystem.read(request)
            return SandboxBrokerResult(
                body: result.data,
                metadata: [
                    ReadMetadataKey.offset: String(result.offset),
                    ReadMetadataKey.totalSize: String(result.totalSize),
                    ReadMetadataKey.eof: result.isEOF ? "true" : "false"
                ]
            )

        case .ping:
            return SandboxBrokerResult(body: Data(), metadata: nil)

        case .createDirectory:
            let request = try SandboxJSON.decoder.decode(CreateDirectoryRequest.self, from: message.body)
            try requireWriteAccess(session: session, rootID: request.rootID)
            if request.restore {
                try requireRestoreAccess(session: session, rootID: request.rootID)
            }
            _ = try fileSystem.createDirectory(request)
            return SandboxBrokerResult(body: Data(), metadata: nil)

        case .uploadBegin:
            let request = try SandboxJSON.decoder.decode(UploadBeginRequest.self, from: message.body)
            try requireWriteAccess(session: session, rootID: request.rootID)
            if request.restore {
                try requireRestoreAccess(session: session, rootID: request.rootID)
            }
            let response = try uploads.begin(request)
            return SandboxBrokerResult(
                body: try SandboxJSON.encoder.encode(response),
                metadata: nil
            )

        case .uploadChunk:
            try requireWriteAccess(session: session)
            guard let uploadID = message.header.metadata?[UploadChunkMetadata.uploadID],
                  let offsetText = message.header.metadata?[UploadChunkMetadata.offset],
                  let offset = Int64(offsetText) else {
                throw SandboxError(code: "invalid_upload", message: "Missing upload metadata")
            }
            let response = try uploads.chunk(
                uploadID: uploadID,
                offset: offset,
                data: message.body
            )
            return SandboxBrokerResult(
                body: try SandboxJSON.encoder.encode(response),
                metadata: nil
            )

        case .uploadCommit:
            try requireWriteAccess(session: session)
            let request = try SandboxJSON.decoder.decode(UploadCommitRequest.self, from: message.body)
            let response = try uploads.commit(uploadID: request.uploadID)
            return SandboxBrokerResult(
                body: try SandboxJSON.encoder.encode(response),
                metadata: nil
            )

        case .uploadCancel:
            try requireWriteAccess(session: session)
            let request = try SandboxJSON.decoder.decode(UploadCancelRequest.self, from: message.body)
            try uploads.cancel(uploadID: request.uploadID)
            return SandboxBrokerResult(body: Data(), metadata: nil)

        case .databaseSnapshot:
            let request = try SandboxJSON.decoder.decode(DatabaseSnapshotRequest.self, from: message.body)
            try requireReadAccess(session: session, rootID: request.rootID)
            let response = try fileSystem.databaseSnapshot(request)
            return SandboxBrokerResult(
                body: try SandboxJSON.encoder.encode(response),
                metadata: nil
            )

        case .databaseRelease:
            let request = try SandboxJSON.decoder.decode(DatabaseReleaseRequest.self, from: message.body)
            try requireReadAccess(session: session, rootID: request.rootID)
            try fileSystem.releaseSnapshot(request)
            return SandboxBrokerResult(body: Data(), metadata: nil)

        case .restoreArchive:
            let request = try SandboxJSON.decoder.decode(ArchiveRestoreRequest.self, from: message.body)
            try requireWriteAccess(session: session, rootID: request.rootID)
            try requireRestoreAccess(session: session, rootID: request.rootID)
            let response = try archiveRestore.restore(request)
            return SandboxBrokerResult(
                body: try SandboxJSON.encoder.encode(response),
                metadata: nil
            )
        }
    }

    private func requireReadAccess(session: SandboxServerSession, rootID: String) throws {
        let permissions = try authenticatedPermissions(session)
        guard permissions.canRead else {
            throw SandboxError(code: "forbidden", message: "Read permission is not granted")
        }
        guard permissions.allows(rootID: rootID) else {
            throw SandboxError(code: "forbidden_root", message: "This sandbox root is not permitted")
        }
    }

    private func requireWriteAccess(session: SandboxServerSession, rootID: String? = nil) throws {
        let permissions = try authenticatedPermissions(session)
        guard permissions.canWrite else {
            throw SandboxError(code: "read_only", message: "Write permission is not granted")
        }
        if let rootID, !permissions.allows(rootID: rootID) {
            throw SandboxError(code: "forbidden_root", message: "This sandbox root is not permitted")
        }
    }

    private func requireRestoreAccess(session: SandboxServerSession, rootID: String) throws {
        let permissions = try authenticatedPermissions(session)
        guard permissions.canRestore else {
            throw SandboxError(code: "restore_forbidden", message: "Restore permission is not granted")
        }
        guard permissions.allows(rootID: rootID) else {
            throw SandboxError(code: "forbidden_root", message: "This sandbox root is not permitted")
        }
    }

    private func authenticatedPermissions(_ session: SandboxServerSession) throws -> SandboxPermissions {
        guard session.isAuthenticated, let permissions = session.permissions else {
            throw SandboxError(code: "unauthorized", message: "Pairing is required")
        }
        return permissions
    }

    private var platformName: String {
        #if os(iOS)
        return "iOS"
        #elseif os(macOS)
        return "macOS"
        #else
        return "Unknown"
        #endif
    }

    private func tokensEqual(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard left.count == right.count else { return false }
        var difference: UInt8 = 0
        for (a, b) in zip(left, right) {
            difference |= a ^ b
        }
        return difference == 0
    }
}
