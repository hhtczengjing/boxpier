import Foundation
import CryptoKit
import ZIPFoundation
import SandboxClient
import SandboxProtocol

public struct BackupProgress {
    public let phase: String
    public let detail: String
    public let completedFiles: Int
    public let totalFiles: Int
    public let fraction: Double?

    public init(
        phase: String,
        detail: String,
        completedFiles: Int,
        totalFiles: Int,
        fraction: Double?
    ) {
        self.phase = phase
        self.detail = detail
        self.completedFiles = completedFiles
        self.totalFiles = totalFiles
        self.fraction = fraction
    }
}

public enum BackupEngineError: LocalizedError {
    case invalidManifest(String)
    case incompatibleBundle(String)
    case unsafePath(String)
    case missingLocalFile(String)
    case invalidBackup(String)

    public var errorDescription: String? {
        switch self {
        case .invalidManifest(let message):
            return "Invalid backup manifest: \(message)"
        case .incompatibleBundle(let message):
            return message
        case .unsafePath(let path):
            return "Unsafe path in backup: \(path)"
        case .missingLocalFile(let path):
            return "Backup file is missing: \(path)"
        case .invalidBackup(let message):
            return message
        }
    }
}

@MainActor
public final class BackupEngine {
    private let connections: ConnectionManager
    private let fileManager = FileManager.default

    public init(connections: ConnectionManager) {
        self.connections = connections
    }

    public static func readManifest(at packageURL: URL) throws -> BackupManifest {
        let manifestURL = packageURL.appendingPathComponent("manifest.json")
        let data = try Data(contentsOf: manifestURL)
        let manifest = try SandboxJSON.decoder.decode(BackupManifest.self, from: data)
        guard manifest.formatVersion == BackupManifest.currentFormatVersion else {
            throw BackupEngineError.invalidManifest("Unsupported format version \(manifest.formatVersion)")
        }
        return manifest
    }

    public func backup(
        hello: HelloResponse,
        destinationURL: URL,
        progress: @escaping (BackupProgress) -> Void
    ) async throws -> URL {
        if fileManager.fileExists(atPath: destinationURL.path) {
            throw BackupEngineError.invalidBackup("The destination already exists. Choose a new backup name.")
        }

        let filesURL = destinationURL.appendingPathComponent("files", isDirectory: true)
        try fileManager.createDirectory(at: filesURL, withIntermediateDirectories: true)

        var entries: [BackupEntry] = []
        let roots = hello.roots.isEmpty ? [RootInfo(id: "container", displayName: "Container")] : hello.roots

        progress(BackupProgress(
            phase: "Scanning",
            detail: "Enumerating sandbox files",
            completedFiles: 0,
            totalFiles: 0,
            fraction: nil
        ))

        for root in roots {
            let scanned = try await listRecursively(rootID: root.id, path: "")
            entries.append(contentsOf: scanned)
        }

        let files = entries.filter { !$0.isDirectory }
        let totalFiles = files.count
        var completedFiles = 0
        var manifestEntries = entries

        for entry in entries where !entry.isDirectory {
            try Task.checkCancellation()
            progress(BackupProgress(
                phase: "Downloading",
                detail: entry.path,
                completedFiles: completedFiles,
                totalFiles: totalFiles,
                fraction: totalFiles > 0 ? Double(completedFiles) / Double(totalFiles) : nil
            ))

            let localURL = try localFileURL(
                filesDirectory: filesURL,
                rootID: entry.rootID,
                relativePath: entry.path
            )
            try fileManager.createDirectory(
                at: localURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            guard fileManager.createFile(atPath: localURL.path, contents: Data()) else {
                throw BackupEngineError.invalidBackup("Unable to create local file for \(entry.path)")
            }
            let handle = try FileHandle(forWritingTo: localURL)
            defer { try? handle.close() }

            var hasher = SHA256()
            var offset: Int64 = 0
            var actualSize: Int64 = 0
            var eof = false

            while !eof {
                try Task.checkCancellation()
                let request = ReadRequest(
                    rootID: entry.rootID,
                    path: entry.path,
                    offset: offset,
                    length: SandboxProtocolConstants.maxChunkSize
                )
                let frame = try await connections.request(
                    operation: .read,
                    body: try SandboxJSON.encoder.encode(request),
                    timeout: 60
                )
                let data = frame.body
                if !data.isEmpty {
                    try handle.seekToEnd()
                    try handle.write(contentsOf: data)
                    hasher.update(data: data)
                    offset += Int64(data.count)
                    actualSize += Int64(data.count)
                }
                eof = frame.header.metadata?[ReadMetadataKey.eof] == "true" || data.isEmpty

                let fileFraction = entry.size > 0 ? min(Double(offset) / Double(entry.size), 1) : 1
                progress(BackupProgress(
                    phase: "Downloading",
                    detail: entry.path,
                    completedFiles: completedFiles,
                    totalFiles: totalFiles,
                    fraction: (Double(completedFiles) + fileFraction) / Double(max(totalFiles, 1))
                ))
            }

            let hash = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            if let entryIndex = manifestEntries.firstIndex(where: {
                $0.rootID == entry.rootID && $0.path == entry.path
            }) {
                let original = manifestEntries[entryIndex]
                manifestEntries[entryIndex] = BackupEntry(
                    rootID: original.rootID,
                    path: original.path,
                    isDirectory: false,
                    size: actualSize,
                    modifiedAt: original.modifiedAt,
                    sha256: hash
                )
            }

            completedFiles += 1
            progress(BackupProgress(
                phase: "Downloading",
                detail: entry.path,
                completedFiles: completedFiles,
                totalFiles: totalFiles,
                fraction: Double(completedFiles) / Double(max(totalFiles, 1))
            ))
        }

        let manifest = BackupManifest(
            appName: hello.appName,
            bundleIdentifier: hello.bundleIdentifier,
            appVersion: hello.appVersion,
            roots: roots,
            entries: manifestEntries.sorted {
                if $0.rootID == $1.rootID { return $0.path < $1.path }
                return $0.rootID < $1.rootID
            }
        )
        let manifestData = try SandboxJSON.encoder.encode(manifest)
        try manifestData.write(to: destinationURL.appendingPathComponent("manifest.json"))

        progress(BackupProgress(
            phase: "Completed",
            detail: destinationURL.path,
            completedFiles: totalFiles,
            totalFiles: totalFiles,
            fraction: 1
        ))
        return destinationURL
    }

    public func restore(
        packageURL: URL,
        hello: HelloResponse,
        allowDifferentBundle: Bool,
        progress: @escaping (BackupProgress) -> Void
    ) async throws {
        let manifest = try Self.readManifest(at: packageURL)
        if manifest.bundleIdentifier != hello.bundleIdentifier && !allowDifferentBundle {
            throw BackupEngineError.incompatibleBundle(
                "Backup belongs to \(manifest.bundleIdentifier), current app is \(hello.bundleIdentifier)"
            )
        }

        let allowedRoots = Set(hello.roots.map(\.id))
        let filesURL = packageURL.appendingPathComponent("files", isDirectory: true)

        for entry in manifest.entries {
            guard allowedRoots.contains(entry.rootID) else {
                throw BackupEngineError.invalidManifest("Root \(entry.rootID) is not available in this app")
            }
            _ = try relativePath(entry.path)
            _ = try localFileURL(
                filesDirectory: filesURL,
                rootID: entry.rootID,
                relativePath: entry.path
            )
        }

        let directories = manifest.entries
            .filter(\.isDirectory)
            .sorted { $0.path.split(separator: "/").count < $1.path.split(separator: "/").count }
        let files = manifest.entries.filter { !$0.isDirectory }
        let totalFiles = files.count
        var completedFiles = 0

        for directory in directories {
            try Task.checkCancellation()
            try await FileUploader.createDirectory(
                rootID: directory.rootID,
                path: directory.path,
                restore: true,
                connections: connections
            )
        }

        for entry in files {
            try Task.checkCancellation()
            let localURL = try localFileURL(
                filesDirectory: filesURL,
                rootID: entry.rootID,
                relativePath: entry.path
            )
            guard fileManager.fileExists(atPath: localURL.path) else {
                throw BackupEngineError.missingLocalFile(entry.path)
            }

            let attributes = try fileManager.attributesOfItem(atPath: localURL.path)
            let localSize = (attributes[.size] as? NSNumber)?.int64Value ?? -1
            guard localSize == entry.size else {
                throw BackupEngineError.invalidBackup("Size mismatch for \(entry.path)")
            }
            let hash = try entry.sha256 ?? sha256(fileURL: localURL)

            progress(BackupProgress(
                phase: "Restoring",
                detail: entry.path,
                completedFiles: completedFiles,
                totalFiles: totalFiles,
                fraction: Double(completedFiles) / Double(max(totalFiles, 1))
            ))

            try await FileUploader.upload(
                fileURL: localURL,
                rootID: entry.rootID,
                path: entry.path,
                sha256: hash,
                expectedOriginal: nil,
                overwrite: true,
                restore: true,
                connections: connections,
                progress: { fileFraction in
                    progress(BackupProgress(
                        phase: "Restoring",
                        detail: entry.path,
                        completedFiles: completedFiles,
                        totalFiles: totalFiles,
                        fraction: (Double(completedFiles) + fileFraction) / Double(max(totalFiles, 1))
                    ))
                }
            )

            completedFiles += 1
            progress(BackupProgress(
                phase: "Restoring",
                detail: entry.path,
                completedFiles: completedFiles,
                totalFiles: totalFiles,
                fraction: Double(completedFiles) / Double(max(totalFiles, 1))
            ))
        }

        progress(BackupProgress(
            phase: "Completed",
            detail: "Restore complete. Restart the app before relying on restored state.",
            completedFiles: totalFiles,
            totalFiles: totalFiles,
            fraction: 1
        ))
    }

    public func downloadFile(
        entry: FileEntry,
        rootID: String = "container",
        destinationURL: URL,
        progress: @escaping (BackupProgress) -> Void
    ) async throws {
        try? fileManager.removeItem(at: destinationURL)
        try fileManager.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        fileManager.createFile(atPath: destinationURL.path, contents: Data())
        let handle = try FileHandle(forWritingTo: destinationURL)
        defer { try? handle.close() }

        try await downloadRemoteFile(
            rootID: rootID,
            path: entry.path,
            expectedSize: entry.size,
            handle: handle
        ) { fraction in
            progress(BackupProgress(
                phase: "Downloading",
                detail: entry.path,
                completedFiles: fraction >= 1 ? 1 : 0,
                totalFiles: 1,
                fraction: fraction
            ))
        }
    }

    public func downloadFolderAsZIP(
        entry: FileEntry,
        rootID: String = "container",
        destinationURL: URL,
        progress: @escaping (BackupProgress) -> Void
    ) async throws {
        let temporaryRoot = fileManager.temporaryDirectory
            .appendingPathComponent("SandboxDownloads/\(UUID().uuidString)", isDirectory: true)
        let localRoot = temporaryRoot.appendingPathComponent(entry.name, isDirectory: true)
        try fileManager.createDirectory(at: localRoot, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: temporaryRoot) }

        let descendants = try await listRecursively(rootID: rootID, path: entry.path)
        let files = descendants.filter { !$0.isDirectory }
        var completed = 0

        for item in descendants {
            let relative = String(item.path.dropFirst(entry.path.count + 1))
            let localURL = localRoot.appendingPathComponent(relative)
            if item.isDirectory {
                try fileManager.createDirectory(at: localURL, withIntermediateDirectories: true)
                continue
            }

            try fileManager.createDirectory(
                at: localURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            fileManager.createFile(atPath: localURL.path, contents: Data())
            let handle = try FileHandle(forWritingTo: localURL)
            defer { try? handle.close() }
            try await downloadRemoteFile(
                rootID: rootID,
                path: item.path,
                expectedSize: item.size,
                handle: handle
            ) { fileFraction in
                progress(BackupProgress(
                    phase: "Downloading",
                    detail: item.path,
                    completedFiles: completed,
                    totalFiles: files.count,
                    fraction: (Double(completed) + fileFraction) / Double(max(files.count, 1))
                ))
            }
            completed += 1
        }

        try? fileManager.removeItem(at: destinationURL)
        try fileManager.zipItem(
            at: localRoot,
            to: destinationURL,
            shouldKeepParent: true,
            compressionMethod: .deflate
        )
        progress(BackupProgress(
            phase: "Completed",
            detail: destinationURL.path,
            completedFiles: files.count,
            totalFiles: files.count,
            fraction: 1
        ))
    }

    public func restoreFolder(
        localFolderURL: URL,
        targetEntry: FileEntry,
        rootID: String = "container",
        progress: @escaping (BackupProgress) -> Void
    ) async throws {
        let temporaryZIP = fileManager.temporaryDirectory
            .appendingPathComponent("SandboxRestore-\(UUID().uuidString).zip")
        defer { try? fileManager.removeItem(at: temporaryZIP) }

        try fileManager.zipItem(
            at: localFolderURL,
            to: temporaryZIP,
            shouldKeepParent: true,
            compressionMethod: .deflate
        )
        let archivePath = "tmp/SandboxExplorer/archives/\(UUID().uuidString).zip"
        let hash = try sha256(fileURL: temporaryZIP)

        try await FileUploader.upload(
            fileURL: temporaryZIP,
            rootID: rootID,
            path: archivePath,
            sha256: hash,
            overwrite: true,
            restore: true,
            connections: connections
        ) { fraction in
            progress(BackupProgress(
                phase: "Uploading",
                detail: targetEntry.path,
                completedFiles: 0,
                totalFiles: 1,
                fraction: fraction
            ))
        }

        let request = ArchiveRestoreRequest(
            rootID: rootID,
            archivePath: archivePath,
            destinationPath: targetEntry.path
        )
        let frame = try await connections.request(
            operation: .restoreArchive,
            body: try SandboxJSON.encoder.encode(request),
            timeout: 120
        )
        _ = try SandboxJSON.decoder.decode(ArchiveRestoreResponse.self, from: frame.body)
        progress(BackupProgress(
            phase: "Completed",
            detail: targetEntry.path,
            completedFiles: 1,
            totalFiles: 1,
            fraction: 1
        ))
    }

    private func downloadRemoteFile(
        rootID: String,
        path: String,
        expectedSize: Int64,
        handle: FileHandle,
        progress: (Double) -> Void
    ) async throws {
        var offset: Int64 = 0
        var eof = false
        while !eof {
            try Task.checkCancellation()
            let request = ReadRequest(
                rootID: rootID,
                path: path,
                offset: offset,
                length: SandboxProtocolConstants.maxChunkSize
            )
            let frame = try await connections.request(
                operation: .read,
                body: try SandboxJSON.encoder.encode(request),
                timeout: 60
            )
            let data = frame.body
            if !data.isEmpty {
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
                offset += Int64(data.count)
            }
            eof = frame.header.metadata?[ReadMetadataKey.eof] == "true" || data.isEmpty
            let fraction = expectedSize > 0 ? min(Double(offset) / Double(expectedSize), 1) : 1
            progress(fraction)
        }
    }

    private func listRecursively(rootID: String, path: String) async throws -> [BackupEntry] {
        if isExcluded(path) {
            return []
        }

        var result: [BackupEntry] = []
        var offset = 0
        let limit = SandboxProtocolConstants.maxListLimit
        var total = Int.max

        while offset < total {
            let request = ListRequest(rootID: rootID, path: path, offset: offset, limit: limit)
            let frame = try await connections.request(
                operation: .list,
                body: try SandboxJSON.encoder.encode(request),
                timeout: 60
            )
            let page = try SandboxJSON.decoder.decode(ListResponse.self, from: frame.body)
            total = page.totalCount
            offset += page.entries.count
            if page.entries.isEmpty { break }

            for entry in page.entries {
                if isExcluded(entry.path) { continue }
                result.append(BackupEntry(
                    rootID: rootID,
                    path: entry.path,
                    isDirectory: entry.isDirectory,
                    size: entry.size,
                    modifiedAt: entry.modifiedAt,
                    sha256: nil
                ))
                if entry.isDirectory {
                    let children = try await listRecursively(rootID: rootID, path: entry.path)
                    result.append(contentsOf: children)
                }
            }
        }
        return result
    }

    private func isExcluded(_ path: String) -> Bool {
        let prefixes = [
            "tmp/SandboxExplorer/uploads",
            "tmp/SandboxExplorer/snapshots"
        ]
        return prefixes.contains { prefix in
            path == prefix || path.hasPrefix(prefix + "/")
        }
    }

    private func localFileURL(filesDirectory: URL, rootID: String, relativePath path: String) throws -> URL {
        let rootFolder = try rootFolderName(rootID)
        let normalized = try relativePath(path)
        let rootURL = filesDirectory.appendingPathComponent(rootFolder, isDirectory: true)
        let url = rootURL.appendingPathComponent(normalized)
        let standardized = url.standardizedFileURL
        let rootPath = rootURL.standardizedFileURL.path
        guard standardized.path == rootPath || standardized.path.hasPrefix(rootPath + "/") else {
            throw BackupEngineError.unsafePath(path)
        }
        return standardized
    }

    private func relativePath(_ path: String) throws -> String {
        guard !path.hasPrefix("/") else {
            throw BackupEngineError.unsafePath(path)
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.contains("..") else {
            throw BackupEngineError.unsafePath(path)
        }
        return components.joined(separator: "/")
    }

    private func rootFolderName(_ rootID: String) throws -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.:")
        guard !rootID.isEmpty,
              rootID.rangeOfCharacter(from: allowed.inverted) == nil,
              rootID != "." && rootID != ".." else {
            throw BackupEngineError.unsafePath(rootID)
        }
        return rootID
    }

    private func sha256(fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 256 * 1024), !data.isEmpty {
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
