import Foundation
import ZIPFoundation
import SandboxProtocol

final class ArchiveRestoreManager {
    private let fileSystem: SandboxFileSystem
    private let fileManager: FileManager

    init(fileSystem: SandboxFileSystem, fileManager: FileManager = .default) {
        self.fileSystem = fileSystem
        self.fileManager = fileManager
    }

    func restore(_ request: ArchiveRestoreRequest) throws -> ArchiveRestoreResponse {
        let archivePath = try fileSystem.validateRelativePath(request.archivePath)
        let archivePrefix = "tmp/SandboxExplorer/archives/"
        guard archivePath.hasPrefix(archivePrefix) else {
            throw SandboxError(code: "invalid_archive", message: "Only managed archives can be restored")
        }

        let destinationPath = try fileSystem.validateRelativePath(request.destinationPath)
        guard !destinationPath.isEmpty,
              !destinationPath.hasPrefix("tmp/SandboxExplorer/") else {
            throw SandboxError(code: "invalid_destination", message: "Invalid folder restore destination")
        }

        let archiveURL = try fileSystem.resolve(rootID: request.rootID, relativePath: archivePath)
        let destinationURL = try fileSystem.resolve(
            rootID: request.rootID,
            relativePath: destinationPath
        )
        guard fileManager.fileExists(atPath: archiveURL.path) else {
            throw SandboxError(code: "archive_not_found", message: "Uploaded archive does not exist")
        }

        try validateEntries(archiveURL: archiveURL)

        let rootURL = try fileSystem.rootURL(rootID: request.rootID)
        let stagingURL = rootURL.appendingPathComponent(
            "tmp/SandboxExplorer/restore-staging/\(UUID().uuidString)",
            isDirectory: true
        )
        let extractionURL = stagingURL.appendingPathComponent("extracted", isDirectory: true)
        try fileManager.createDirectory(at: extractionURL, withIntermediateDirectories: true)

        do {
            try fileManager.unzipItem(at: archiveURL, to: extractionURL)
            let payloadURL = try self.payloadURL(in: extractionURL)
            try fileManager.createDirectory(
                at: destinationURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )

            var oldItemURL: URL?
            if fileManager.fileExists(atPath: destinationURL.path) {
                let rollbackURL = stagingURL.appendingPathComponent("previous", isDirectory: true)
                try fileManager.moveItem(at: destinationURL, to: rollbackURL)
                oldItemURL = rollbackURL
            }

            do {
                try fileManager.moveItem(at: payloadURL, to: destinationURL)
            } catch {
                if let oldItemURL {
                    try? fileManager.moveItem(at: oldItemURL, to: destinationURL)
                }
                throw error
            }

            try? fileManager.removeItem(at: stagingURL)
            try? fileManager.removeItem(at: archiveURL)
            return ArchiveRestoreResponse(path: destinationPath)
        } catch {
            try? fileManager.removeItem(at: stagingURL)
            throw error
        }
    }

    private func validateEntries(archiveURL: URL) throws {
        let archive = try Archive(url: archiveURL, accessMode: .read)
        for entry in archive {
            guard entry.type != .symlink else {
                throw SandboxError(code: "unsafe_archive", message: "Symlinks are not allowed in restore archives")
            }
            let path = entry.path
            guard !path.hasPrefix("/"), !path.contains("\\") else {
                throw SandboxError(code: "unsafe_archive", message: "Unsafe path in archive")
            }
            let components = path.split(separator: "/", omittingEmptySubsequences: true)
            guard !components.contains("..") else {
                throw SandboxError(code: "unsafe_archive", message: "Path traversal in archive")
            }
        }
    }

    private func payloadURL(in extractionURL: URL) throws -> URL {
        let contents = try fileManager.contentsOfDirectory(
            at: extractionURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        )
        if contents.count == 1,
           let only = contents.first,
           (try? only.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            return only
        }
        return extractionURL
    }
}
