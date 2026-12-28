import Foundation
import CryptoKit
import SandboxClient
import SandboxProtocol

@MainActor
public enum FileUploader {
    private enum Source {
        case data(Data)
        case file(URL, size: Int64)

        var size: Int64 {
            switch self {
            case .data(let data):
                return Int64(data.count)
            case .file(_, let size):
                return size
            }
        }
    }

    public static func createDirectory(
        rootID: String = "container",
        path: String,
        restore: Bool = false,
        connections: ConnectionManager
    ) async throws {
        let request = CreateDirectoryRequest(
            rootID: rootID,
            path: path,
            createIntermediates: true,
            restore: restore
        )
        _ = try await connections.request(
            operation: .createDirectory,
            body: try SandboxJSON.encoder.encode(request)
        )
    }

    @discardableResult
    public static func upload(
        data: Data,
        rootID: String = "container",
        path: String,
        expectedOriginal entry: FileEntry? = nil,
        overwrite: Bool = true,
        restore: Bool = false,
        connections: ConnectionManager,
        progress: ((Double) -> Void)? = nil
    ) async throws -> UploadCommitResponse {
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return try await upload(
            source: .data(data),
            rootID: rootID,
            path: path,
            sha256: hash,
            expectedOriginal: entry,
            overwrite: overwrite,
            restore: restore,
            connections: connections,
            progress: progress
        )
    }

    @discardableResult
    public static func upload(
        fileURL: URL,
        rootID: String = "container",
        path: String,
        sha256: String,
        expectedOriginal entry: FileEntry? = nil,
        overwrite: Bool = true,
        restore: Bool = true,
        connections: ConnectionManager,
        progress: ((Double) -> Void)? = nil
    ) async throws -> UploadCommitResponse {
        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        return try await upload(
            source: .file(fileURL, size: size),
            rootID: rootID,
            path: path,
            sha256: sha256,
            expectedOriginal: entry,
            overwrite: overwrite,
            restore: restore,
            connections: connections,
            progress: progress
        )
    }

    public static func checksum(fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 256 * 1024), !data.isEmpty {
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func upload(
        source: Source,
        rootID: String,
        path: String,
        sha256: String,
        expectedOriginal entry: FileEntry?,
        overwrite: Bool,
        restore: Bool,
        connections: ConnectionManager,
        progress: ((Double) -> Void)?
    ) async throws -> UploadCommitResponse {
        let beginRequest = UploadBeginRequest(
            rootID: rootID,
            path: path,
            expectedSize: source.size,
            sha256: sha256,
            overwrite: overwrite,
            createParentDirectories: true,
            expectedModifiedAt: entry?.modifiedAt,
            expectedSizeBeforeWrite: entry?.size,
            restore: restore
        )

        let beginFrame = try await connections.request(
            operation: .uploadBegin,
            body: try SandboxJSON.encoder.encode(beginRequest)
        )
        let begin = try SandboxJSON.decoder.decode(UploadBeginResponse.self, from: beginFrame.body)
        let chunkSize = begin.chunkSize

        let fileHandle: FileHandle?
        if case .file(let url, _) = source {
            fileHandle = try FileHandle(forReadingFrom: url)
        } else {
            fileHandle = nil
        }
        defer { try? fileHandle?.close() }

        do {
            var offset: Int64 = 0
            while offset < source.size {
                let length = min(chunkSize, Int(source.size - offset))
                let chunk: Data
                switch source {
                case .data(let data):
                    chunk = data.subdata(in: Int(offset)..<(Int(offset) + length))
                case .file:
                    try fileHandle?.seek(toOffset: UInt64(offset))
                    chunk = try fileHandle?.read(upToCount: length) ?? Data()
                }
                guard chunk.count == length else {
                    throw SandboxError(code: "local_read_failed", message: "Unable to read the complete local file")
                }

                _ = try await connections.request(
                    operation: .uploadChunk,
                    body: chunk,
                    metadata: [
                        UploadChunkMetadata.uploadID: begin.uploadID,
                        UploadChunkMetadata.offset: String(offset)
                    ],
                    timeout: 60
                )
                offset += Int64(length)
                progress?(Double(offset) / Double(max(source.size, 1)))
            }

            let commit = UploadCommitRequest(uploadID: begin.uploadID)
            let frame = try await connections.request(
                operation: .uploadCommit,
                body: try SandboxJSON.encoder.encode(commit),
                timeout: 60
            )
            return try SandboxJSON.decoder.decode(UploadCommitResponse.self, from: frame.body)
        } catch {
            let cancel = UploadCancelRequest(uploadID: begin.uploadID)
            if let cancelData = try? SandboxJSON.encoder.encode(cancel) {
                _ = try? await connections.request(operation: .uploadCancel, body: cancelData)
            }
            throw error
        }
    }
}
