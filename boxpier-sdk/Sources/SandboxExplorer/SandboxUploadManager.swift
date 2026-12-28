import Foundation
import CryptoKit
import SandboxProtocol

final class SandboxUploadManager {
    private final class Session {
        let request: UploadBeginRequest
        let normalizedPath: String
        let stagingURL: URL
        var receivedBytes: Int64 = 0
        var hasher = SHA256()

        init(request: UploadBeginRequest, normalizedPath: String, stagingURL: URL) {
            self.request = request
            self.normalizedPath = normalizedPath
            self.stagingURL = stagingURL
        }
    }

    private let fileSystem: SandboxFileSystem
    private let fileManager: FileManager
    private let lock = NSLock()
    private var sessions: [String: Session] = [:]

    init(fileSystem: SandboxFileSystem, fileManager: FileManager = .default) {
        self.fileSystem = fileSystem
        self.fileManager = fileManager
    }

    func begin(_ request: UploadBeginRequest) throws -> UploadBeginResponse {
        guard request.expectedSize >= 0 else {
            throw SandboxError(code: "invalid_size", message: "Expected size must not be negative")
        }

        let normalizedPath = try fileSystem.validateRelativePath(request.path)
        if request.createParentDirectories {
            let parent = (normalizedPath as NSString).deletingLastPathComponent
            if !parent.isEmpty {
                try fileSystem.createDirectory(
                    CreateDirectoryRequest(
                        rootID: request.rootID,
                        path: parent,
                        createIntermediates: true
                    )
                )
            }
        }

        try validateDestination(request: request, normalizedPath: normalizedPath)

        let rootURL = try fileSystem.rootURL(rootID: request.rootID)
        let stagingDirectory = rootURL
            .appendingPathComponent("tmp/SandboxExplorer/uploads", isDirectory: true)
        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)

        let uploadID = UUID().uuidString
        let stagingURL = stagingDirectory.appendingPathComponent("\(uploadID).upload")
        guard fileManager.createFile(atPath: stagingURL.path, contents: Data()) else {
            throw SandboxError(code: "upload_create_failed", message: "Unable to create temporary upload file")
        }

        let session = Session(
            request: request,
            normalizedPath: normalizedPath,
            stagingURL: stagingURL
        )
        lock.lock()
        sessions[uploadID] = session
        lock.unlock()

        return UploadBeginResponse(uploadID: uploadID)
    }

    func chunk(uploadID: String, offset: Int64, data: Data) throws -> UploadChunkResponse {
        lock.lock()
        defer { lock.unlock() }

        guard let session = sessions[uploadID] else {
            throw SandboxError(code: "upload_not_found", message: "Upload session does not exist")
        }
        guard offset == session.receivedBytes else {
            throw SandboxError(code: "invalid_offset", message: "Upload chunks must be sequential")
        }
        guard session.receivedBytes + Int64(data.count) <= session.request.expectedSize else {
            throw SandboxError(code: "upload_too_large", message: "Upload exceeds the declared size")
        }

        let handle = try FileHandle(forWritingTo: session.stagingURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
        session.hasher.update(data: data)
        session.receivedBytes += Int64(data.count)
        return UploadChunkResponse(receivedBytes: session.receivedBytes)
    }

    func commit(uploadID: String) throws -> UploadCommitResponse {
        lock.lock()
        defer { lock.unlock() }

        guard let session = sessions[uploadID] else {
            throw SandboxError(code: "upload_not_found", message: "Upload session does not exist")
        }

        do {
            guard session.receivedBytes == session.request.expectedSize else {
                throw SandboxError(code: "incomplete_upload", message: "Uploaded byte count does not match expected size")
            }

            let digest = session.hasher.finalize()
            let actualHash = digest.map { String(format: "%02x", $0) }.joined()
            if let expectedHash = session.request.sha256?.lowercased(),
               !expectedHash.isEmpty,
               expectedHash != actualHash {
                throw SandboxError(code: "checksum_mismatch", message: "Uploaded file checksum does not match")
            }

            try validateDestination(
                request: session.request,
                normalizedPath: session.normalizedPath
            )
            let destination = try fileSystem.resolve(
                rootID: session.request.rootID,
                relativePath: session.normalizedPath
            )

            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: destination.path, isDirectory: &isDirectory),
               isDirectory.boolValue {
                throw SandboxError(code: "not_file", message: "Cannot replace a directory with a file")
            }

            if fileManager.fileExists(atPath: destination.path) {
                _ = try fileManager.replaceItemAt(destination, withItemAt: session.stagingURL)
            } else {
                try fileManager.moveItem(at: session.stagingURL, to: destination)
            }

            sessions.removeValue(forKey: uploadID)
            return UploadCommitResponse(
                path: session.normalizedPath,
                size: session.receivedBytes,
                sha256: actualHash
            )
        } catch {
            try? fileManager.removeItem(at: session.stagingURL)
            sessions.removeValue(forKey: uploadID)
            throw error
        }
    }

    func cancel(uploadID: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let session = sessions.removeValue(forKey: uploadID) else {
            throw SandboxError(code: "upload_not_found", message: "Upload session does not exist")
        }
        try? fileManager.removeItem(at: session.stagingURL)
    }

    private func validateDestination(request: UploadBeginRequest, normalizedPath: String) throws {
        let destination = try fileSystem.resolve(
            rootID: request.rootID,
            relativePath: normalizedPath
        )
        let exists = fileManager.fileExists(atPath: destination.path)

        if exists && !request.overwrite {
            throw SandboxError(code: "file_exists", message: "A file already exists at the destination")
        }

        if let expectedSize = request.expectedSizeBeforeWrite {
            guard exists else {
                throw SandboxError(code: "conflict", message: "The original file no longer exists")
            }
            let values = try? destination.resourceValues(forKeys: [.fileSizeKey])
            let actualSize = Int64(values?.fileSize ?? -1)
            guard actualSize == expectedSize else {
                throw SandboxError(code: "conflict", message: "The file changed after it was previewed")
            }
        }

        if let expectedModifiedAt = request.expectedModifiedAt {
            guard exists else {
                throw SandboxError(code: "conflict", message: "The original file no longer exists")
            }
            let values = try? destination.resourceValues(forKeys: [.contentModificationDateKey])
            let actualModifiedAt = values?.contentModificationDate?.timeIntervalSince1970
            guard let actualModifiedAt,
                  abs(actualModifiedAt - expectedModifiedAt) < 0.001 else {
                throw SandboxError(code: "conflict", message: "The file changed after it was previewed")
            }
        }
    }
}
