import Foundation
import SQLite3
import SandboxProtocol

public struct SandboxRoot: Equatable {
    public let id: String
    public let displayName: String
    public let url: URL

    public init(id: String, displayName: String, url: URL) {
        self.id = id
        self.displayName = displayName
        self.url = url
    }

    public static func container(homeDirectory: String = NSHomeDirectory()) -> SandboxRoot {
        SandboxRoot(
            id: "container",
            displayName: "App Sandbox",
            url: URL(fileURLWithPath: homeDirectory, isDirectory: true)
        )
    }

    public static func appGroup(identifier: String) -> SandboxRoot? {
        guard let url = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: identifier
        ) else {
            return nil
        }
        return SandboxRoot(
            id: "appGroup:\(identifier)",
            displayName: "App Group • \(identifier)",
            url: url
        )
    }

    public var info: RootInfo {
        RootInfo(id: id, displayName: displayName)
    }
}

public struct SandboxReadResult {
    public let data: Data
    public let offset: Int64
    public let totalSize: Int64
    public let isEOF: Bool

    public init(data: Data, offset: Int64, totalSize: Int64, isEOF: Bool) {
        self.data = data
        self.offset = offset
        self.totalSize = totalSize
        self.isEOF = isEOF
    }
}

public final class SandboxFileSystem {
    private let roots: [String: SandboxRoot]
    private let fileManager: FileManager

    public init(roots: [SandboxRoot], fileManager: FileManager = .default) {
        var rootByID: [String: SandboxRoot] = [:]
        for root in roots {
            rootByID[root.id] = root
        }
        self.roots = rootByID
        self.fileManager = fileManager
    }

    public convenience init(
        homeDirectory: String = NSHomeDirectory(),
        appGroupIdentifiers: [String] = []
    ) {
        var roots = [SandboxRoot.container(homeDirectory: homeDirectory)]
        for identifier in appGroupIdentifiers {
            if let group = SandboxRoot.appGroup(identifier: identifier) {
                roots.append(group)
            }
        }
        self.init(roots: roots)
    }

    public var rootInfos: [RootInfo] {
        roots.values
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
            .map(\.info)
    }

    public func list(_ request: ListRequest) throws -> ListResponse {
        let normalizedPath = try validateRelativePath(request.path)
        let directoryURL = try resolve(rootID: request.rootID, relativePath: normalizedPath)

        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: directoryURL.path, isDirectory: &isDirectory) else {
            throw SandboxError(code: "not_found", message: "Directory does not exist")
        }
        guard isDirectory.boolValue else {
            throw SandboxError(code: "not_directory", message: "The selected path is not a directory")
        }

        let propertyKeys: [URLResourceKey] = [
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .contentModificationDateKey
        ]
        let childURLs = try fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: propertyKeys,
            options: []
        )

        let entries = childURLs.map { childURL -> FileEntry in
            let values = try? childURL.resourceValues(forKeys: Set(propertyKeys))
            let name = childURL.lastPathComponent
            let childPath = join(normalizedPath, name)
            let isDirectory = values?.isDirectory ?? false
            return FileEntry(
                name: name,
                path: childPath,
                isDirectory: isDirectory,
                isSymlink: values?.isSymbolicLink ?? false,
                size: isDirectory ? 0 : Int64(values?.fileSize ?? 0),
                modifiedAt: values?.contentModificationDate?.timeIntervalSince1970
            )
        }
        .sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }

        let limit = min(max(request.limit, 1), SandboxProtocolConstants.maxListLimit)
        let offset = max(request.offset, 0)
        let page: [FileEntry]
        if offset >= entries.count {
            page = []
        } else {
            page = Array(entries[offset..<min(offset + limit, entries.count)])
        }

        return ListResponse(
            rootID: request.rootID,
            path: normalizedPath,
            entries: page,
            totalCount: entries.count,
            offset: offset,
            limit: limit
        )
    }

    public func read(_ request: ReadRequest) throws -> SandboxReadResult {
        guard request.offset >= 0 else {
            throw SandboxError(code: "invalid_offset", message: "Offset must not be negative")
        }
        guard request.length > 0, request.length <= SandboxProtocolConstants.maxChunkSize else {
            throw SandboxError(code: "invalid_length", message: "Read length is outside the supported range")
        }

        let normalizedPath = try validateRelativePath(request.path)
        let fileURL = try resolve(rootID: request.rootID, relativePath: normalizedPath)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: fileURL.path, isDirectory: &isDirectory) else {
            throw SandboxError(code: "not_found", message: "File does not exist")
        }
        guard !isDirectory.boolValue else {
            throw SandboxError(code: "not_file", message: "The selected path is a directory")
        }

        let attributes = try? fileURL.resourceValues(forKeys: [.fileSizeKey])
        let totalSize = Int64(attributes?.fileSize ?? 0)
        guard request.offset <= totalSize else {
            throw SandboxError(code: "invalid_offset", message: "Offset is past the end of the file")
        }

        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(request.offset))
        let data = try handle.read(upToCount: request.length) ?? Data()
        let isEOF = request.offset + Int64(data.count) >= totalSize
        return SandboxReadResult(
            data: data,
            offset: request.offset,
            totalSize: totalSize,
            isEOF: isEOF
        )
    }

    @discardableResult
    public func createDirectory(_ request: CreateDirectoryRequest) throws -> String {
        let normalizedPath = try validateRelativePath(request.path)
        let directoryURL = try resolve(rootID: request.rootID, relativePath: normalizedPath)
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: directoryURL.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw SandboxError(code: "not_directory", message: "A file already exists at this path")
            }
            return normalizedPath
        }

        try fileManager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: request.createIntermediates
        )
        return normalizedPath
    }

    public func databaseSnapshot(_ request: DatabaseSnapshotRequest) throws -> DatabaseSnapshotResponse {
        let sourcePath = try validateRelativePath(request.path)
        let sourceURL = try resolve(rootID: request.rootID, relativePath: sourcePath)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: sourceURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            throw SandboxError(code: "not_found", message: "Database file does not exist")
        }

        let rootURL = try rootURL(rootID: request.rootID)
        let snapshotDirectory = rootURL.appendingPathComponent(
            "tmp/SandboxExplorer/snapshots",
            isDirectory: true
        )
        try fileManager.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
        let snapshotName = "\(UUID().uuidString).sqlite"
        let destinationURL = snapshotDirectory.appendingPathComponent(snapshotName)
        let relativeSnapshotPath = "tmp/SandboxExplorer/snapshots/\(snapshotName)"

        var source: OpaquePointer?
        let openFlags = SQLITE_OPEN_READWRITE
        guard sqlite3_open_v2(sourceURL.path, &source, openFlags, nil) == SQLITE_OK,
              let source else {
            if let source { sqlite3_close(source) }
            throw SandboxError(code: "database_open_failed", message: "Unable to open source database")
        }
        sqlite3_busy_timeout(source, 3_000)
        defer { sqlite3_close(source) }

        var destination: OpaquePointer?
        guard sqlite3_open_v2(
            destinationURL.path,
            &destination,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,
            nil
        ) == SQLITE_OK, let destination else {
            if let destination { sqlite3_close(destination) }
            try? fileManager.removeItem(at: destinationURL)
            throw SandboxError(code: "database_snapshot_failed", message: "Unable to create snapshot database")
        }
        defer { sqlite3_close(destination) }

        guard let backup = sqlite3_backup_init(destination, "main", source, "main") else {
            let message = String(cString: sqlite3_errmsg(destination))
            try? fileManager.removeItem(at: destinationURL)
            throw SandboxError(code: "database_snapshot_failed", message: message)
        }

        let stepResult = sqlite3_backup_step(backup, -1)
        sqlite3_backup_finish(backup)
        guard stepResult == SQLITE_DONE else {
            let message = String(cString: sqlite3_errmsg(destination))
            try? fileManager.removeItem(at: destinationURL)
            throw SandboxError(code: "database_snapshot_failed", message: message)
        }

        let values = try? destinationURL.resourceValues(forKeys: [.fileSizeKey])
        return DatabaseSnapshotResponse(
            rootID: request.rootID,
            snapshotPath: relativeSnapshotPath,
            size: Int64(values?.fileSize ?? 0)
        )
    }

    public func releaseSnapshot(_ request: DatabaseReleaseRequest) throws {
        let normalizedPath = try validateRelativePath(request.snapshotPath)
        let prefix = "tmp/SandboxExplorer/snapshots/"
        guard normalizedPath.hasPrefix(prefix) else {
            throw SandboxError(code: "invalid_snapshot", message: "Only managed snapshots can be released")
        }
        let url = try resolve(rootID: request.rootID, relativePath: normalizedPath)
        try? fileManager.removeItem(at: url)
    }

    func rootURL(rootID: String) throws -> URL {
        guard let root = roots[rootID] else {
            throw SandboxError(code: "unknown_root", message: "Unknown sandbox root")
        }
        return root.url.standardizedFileURL
    }

    func resolve(rootID: String, relativePath: String) throws -> URL {
        guard let root = roots[rootID] else {
            throw SandboxError(code: "unknown_root", message: "Unknown sandbox root")
        }

        let rootURL = root.url.standardizedFileURL
        var candidate = rootURL
        for component in relativePath.split(separator: "/", omittingEmptySubsequences: true) {
            candidate.appendPathComponent(String(component))
        }
        candidate = candidate.standardizedFileURL

        guard isWithin(candidate.path, root: rootURL.path) else {
            throw SandboxError(code: "path_escape", message: "Path escapes the sandbox root")
        }

        let resolvedRoot = rootURL.resolvingSymlinksInPath()
        let resolvedCandidate = candidate.resolvingSymlinksInPath()
        guard isWithin(resolvedCandidate.path, root: resolvedRoot.path) else {
            throw SandboxError(code: "path_escape", message: "Symbolic link points outside the sandbox root")
        }
        return resolvedCandidate
    }

    func validateRelativePath(_ path: String) throws -> String {
        guard !path.hasPrefix("/") else {
            throw SandboxError(code: "invalid_path", message: "Absolute paths are not allowed")
        }

        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.contains("..") else {
            throw SandboxError(code: "path_escape", message: "Parent path components are not allowed")
        }
        return components.joined(separator: "/")
    }

    private func isWithin(_ path: String, root: String) -> Bool {
        if path == root {
            return true
        }
        return path.hasPrefix(root + "/")
    }

    private func join(_ directory: String, _ name: String) -> String {
        directory.isEmpty ? name : directory + "/" + name
    }
}
