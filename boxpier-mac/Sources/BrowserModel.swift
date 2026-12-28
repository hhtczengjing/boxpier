import AppKit
import Foundation
import Combine
import SandboxClient
import SandboxBackup
import SandboxProtocol

enum PreviewState {
    case idle
    case loading
    case text(String, truncated: Bool)
    case image(NSImage)
    case sqlite(SQLitePreviewModel)
    case unsupported(String)
    case failed(String)
}

@MainActor
final class BrowserModel: ObservableObject {
    @Published private(set) var devices: [SandboxDevice] = []
    @Published var selectedDeviceID: String? = DeviceSelectionPolicy.automaticDeviceID
    @Published var token = "debug-token"
    @Published private(set) var port: UInt16 = SandboxProtocolConstants.defaultPort

    @Published private(set) var connectionState: SandboxConnectionState = .idle
    @Published private(set) var hello: HelloResponse?
    @Published private(set) var permissions: SandboxPermissions = .readOnly

    @Published private(set) var isRoutingAutomatically = false
    var isConnecting: Bool { connectionState.isBusy || isRoutingAutomatically }
    var isConnected: Bool { connectionState.isConnected }
    var connectionStatus: String { connectionState.displayText }
    var canSaveText: Bool {
        permissions.canWrite && !isTextTruncated && !isSavingText && currentFile != nil
    }

    var isTextPreview: Bool {
        if case .text(_, _) = preview { return true }
        return false
    }

    @Published private(set) var isLoadingDirectory = false
    @Published private(set) var currentPath = ""
    @Published private(set) var entries: [FileEntry] = []
    @Published private(set) var totalEntryCount = 0

    @Published private(set) var currentFile: FileEntry?
    @Published private(set) var preview: PreviewState = .idle
    @Published private(set) var fileTransferProgress: Double?
    @Published var draftText = ""
    @Published private(set) var isTextTruncated = false
    @Published private(set) var isSavingText = false
    @Published private(set) var isUploadingFile = false
    @Published private(set) var saveMessage: String?
    @Published private(set) var isBackupBusy = false
    @Published private(set) var backupProgress: BackupProgress?

    @Published var errorMessage: String?
    @Published var isShowingError = false

    let registry: DeviceRegistry
    let connections: ConnectionManager
    private let backupEngine: BackupEngine

    private var cancellables = Set<AnyCancellable>()
    private var sessionCancellables = Set<AnyCancellable>()
    private var boundDeviceID: String?
    private var usesAutomaticSelection = true
    private var hasLoadedRoot = false
    private var directoryGeneration = 0
    private var previewGeneration = 0
    private var sqliteCacheURL: URL?
    private var shouldAutoConnectSimulator = false
    private var launchOpenPath: String?

    init() {
        let registry = DeviceRegistry()
        self.registry = registry
        let connections = ConnectionManager(registry: registry)
        self.connections = connections
        self.backupEngine = BackupEngine(connections: connections)
        connections.pairingToken = token

        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        shouldAutoConnectSimulator = arguments.contains("--auto-connect-simulator")
        if let index = arguments.firstIndex(of: "--open-path"), index + 1 < arguments.count {
            launchOpenPath = arguments[index + 1]
        }
        #endif

        registry.$devices
            .receive(on: RunLoop.main)
            .sink { [weak self] devices in
                guard let self else { return }
                self.devices = devices
                #if DEBUG
                if self.shouldAutoConnectSimulator,
                   devices.contains(where: { $0.id == "simulator-loopback" }) {
                    self.shouldAutoConnectSimulator = false
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        self.connectSimulator()
                    }
                }
                #endif
            }
            .store(in: &cancellables)

        connections.$activeDeviceID
            .receive(on: RunLoop.main)
            .sink { [weak self] deviceID in
                guard let self else { return }
                if let deviceID, !self.usesAutomaticSelection {
                    self.selectedDeviceID = deviceID
                }
                self.bindActiveSession(deviceID: deviceID)
            }
            .store(in: &cancellables)

        connections.$isRoutingAutomatically
            .receive(on: RunLoop.main)
            .sink { [weak self] routing in
                self?.isRoutingAutomatically = routing
            }
            .store(in: &cancellables)
    }

    var pathComponents: [String] {
        currentPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    var rootDisplayName: String {
        hello?.roots.first?.displayName ?? "Container"
    }

    var currentRootID: String {
        hello?.roots.first?.id ?? "container"
    }

    func navigateToCrumb(index: Int?) {
        let components = pathComponents
        let path: String
        if let index {
            guard index >= 0, index < components.count else { return }
            path = components[0...index].joined(separator: "/")
        } else {
            path = ""
        }
        Task { await loadDirectory(path: path) }
    }

    var appTitle: String {
        guard let hello else { return "BoxPier" }
        return "\(hello.appName) • \(hello.bundleIdentifier)"
    }

    var resolvedDeviceID: String? {
        if usesAutomaticSelection {
            return registry.preferredDevice?.id
        }
        return selectedDeviceID
    }

    var preferredDeviceName: String? {
        guard usesAutomaticSelection else { return nil }
        return registry.preferredDevice?.name
    }

    func connectSelectedDevice() {
        let isAutomatic = selectedDeviceID == DeviceSelectionPolicy.automaticDeviceID
        usesAutomaticSelection = isAutomatic

        let deviceID: String?
        if isAutomatic {
            deviceID = registry.preferredDevice?.id
        } else {
            deviceID = selectedDeviceID
        }

        guard let deviceID else {
            present("No device is available. Connect a USB device or wait for a Bonjour service.")
            return
        }

        if isAutomatic {
            connectAutomatically()
        } else {
            connect(deviceID: deviceID)
        }
    }

    func connectSimulator() {
        usesAutomaticSelection = false
        selectedDeviceID = "simulator-loopback"
        connect(deviceID: "simulator-loopback")
    }

    func selectionDidChange() {
        guard let selectedDeviceID else { return }
        usesAutomaticSelection = selectedDeviceID == DeviceSelectionPolicy.automaticDeviceID
        guard !usesAutomaticSelection else { return }
        connections.activate(deviceID: selectedDeviceID)
    }

    func activateSession(deviceID: String) {
        usesAutomaticSelection = false
        selectedDeviceID = deviceID
        connections.activate(deviceID: deviceID)
    }

    func disconnect() {
        guard let activeDeviceID = connections.activeDeviceID else { return }
        connections.disconnect(deviceID: activeDeviceID)
        resetBrowserState()
        connectionState = .disconnected
    }

    private func connect(deviceID: String) {
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            present("Enter the pairing token shown by the iOS sample app.")
            return
        }
        connections.pairingToken = trimmedToken
        if !usesAutomaticSelection {
            selectedDeviceID = deviceID
        }

        if connections.session(for: deviceID).state.isConnected {
            connections.activate(deviceID: deviceID)
            if !hasLoadedRoot {
                hasLoadedRoot = true
                Task { await loadInitialDirectory() }
            }
        } else {
            Task {
                await connections.connect(deviceID: deviceID)
                if case .failed(let message) = connections.sessions[deviceID]?.state {
                    present(message)
                }
            }
        }
    }

    private func connectAutomatically() {
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            present("Enter the pairing token shown by the iOS sample app.")
            return
        }
        connections.pairingToken = trimmedToken

        Task {
            let succeeded = await connections.connectAutomatically()
            if !succeeded, let report = connections.lastRouteReport {
                present(report)
            }
        }
    }

    func refresh() {
        Task { await loadDirectory(path: currentPath) }
    }

    func open(_ entry: FileEntry) {
        if entry.isDirectory {
            Task { await loadDirectory(path: entry.path) }
        } else {
            Task { await previewFile(entry) }
        }
    }

    func saveText() {
        guard let entry = currentFile, canSaveText else { return }
        let data = Data(draftText.utf8)
        isSavingText = true
        saveMessage = nil

        Task {
            defer {
                isSavingText = false
                fileTransferProgress = nil
            }

            do {
                _ = try await FileUploader.upload(
                    data: data,
                    path: entry.path,
                    expectedOriginal: entry,
                    connections: connections,
                    progress: { [weak self] progress in
                        self?.fileTransferProgress = progress
                    }
                )
                saveMessage = "Saved"
                try await refreshDirectoryMetadata()
            } catch {
                present(error.localizedDescription)
            }
        }
    }

    func uploadFile() {
        guard permissions.canWrite else {
            present("This connection is read-only.")
            return
        }

        let panel = NSOpenPanel()
        panel.title = "Upload a file to \(currentPath.isEmpty ? "Container" : currentPath)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let sourceURL = panel.url else { return }

        let destinationPath = currentPath.isEmpty
            ? sourceURL.lastPathComponent
            : currentPath + "/" + sourceURL.lastPathComponent
        let existing = entries.first { $0.path == destinationPath }
        if existing != nil && !confirmOverwrite(name: sourceURL.lastPathComponent) {
            return
        }

        isUploadingFile = true
        Task {
            defer {
                isUploadingFile = false
                fileTransferProgress = nil
            }

            do {
                let data = try Data(contentsOf: sourceURL)
                _ = try await FileUploader.upload(
                    data: data,
                    path: destinationPath,
                    expectedOriginal: existing,
                    connections: connections,
                    progress: { [weak self] progress in
                        self?.fileTransferProgress = progress
                    }
                )
                await loadDirectory(path: currentPath)
            } catch {
                present(error.localizedDescription)
            }
        }
    }

    func downloadEntry(_ entry: FileEntry) {
        let panel = NSSavePanel()
        panel.title = entry.isDirectory ? "Download folder as ZIP" : "Download file"
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = entry.isDirectory ? "\(entry.name).zip" : entry.name
        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }

        isBackupBusy = true
        backupProgress = BackupProgress(
            phase: "Preparing download",
            detail: entry.path,
            completedFiles: 0,
            totalFiles: 1,
            fraction: nil
        )

        Task {
            defer {
                isBackupBusy = false
                backupProgress = nil
            }

            do {
                if entry.isDirectory {
                    try await backupEngine.downloadFolderAsZIP(
                        entry: entry,
                        rootID: currentRootID,
                        destinationURL: destinationURL
                    ) { [weak self] progress in
                        self?.backupProgress = progress
                    }
                } else {
                    try await backupEngine.downloadFile(
                        entry: entry,
                        rootID: currentRootID,
                        destinationURL: destinationURL
                    ) { [weak self] progress in
                        self?.backupProgress = progress
                    }
                }
                NSWorkspace.shared.activateFileViewerSelecting([destinationURL])
            } catch is CancellationError {
                backupProgress = nil
            } catch {
                present(error.localizedDescription)
            }
        }
    }

    func restoreEntryFromLocal(_ entry: FileEntry) {
        guard permissions.canWrite else {
            present("This connection is read-only.")
            return
        }
        if entry.isDirectory && !permissions.canRestore {
            present("Folder restore requires Restore permission.")
            return
        }

        let panel = NSOpenPanel()
        panel.title = entry.isDirectory
            ? "Select a local folder to replace \(entry.name)"
            : "Select a local file to replace \(entry.name)"
        panel.canChooseDirectories = entry.isDirectory
        panel.canChooseFiles = !entry.isDirectory
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let localURL = panel.url else { return }

        let alert = NSAlert()
        alert.messageText = "Back up “\(entry.name)” before replacing it?"
        alert.informativeText = entry.isDirectory
            ? "The current folder will be downloaded as a ZIP before the folder is replaced."
            : "The current file will be downloaded before it is replaced."
        alert.addButton(withTitle: "Back Up & Replace")
        alert.addButton(withTitle: "Replace Without Backup")
        alert.addButton(withTitle: "Cancel")
        let response = alert.runModal()
        guard response != .alertThirdButtonReturn else { return }
        let shouldBackup = response == .alertFirstButtonReturn

        isBackupBusy = true
        backupProgress = BackupProgress(
            phase: "Preparing restore",
            detail: entry.path,
            completedFiles: 0,
            totalFiles: 1,
            fraction: nil
        )

        Task {
            defer {
                isBackupBusy = false
                backupProgress = nil
            }

            do {
                if shouldBackup {
                    let completed = await backupEntryBeforeOverwrite(entry)
                    guard completed else { return }
                }

                if entry.isDirectory {
                    try await backupEngine.restoreFolder(
                        localFolderURL: localURL,
                        targetEntry: entry,
                        rootID: currentRootID
                    ) { [weak self] progress in
                        self?.backupProgress = progress
                    }
                } else {
                    let hash = try FileUploader.checksum(fileURL: localURL)
                    try await FileUploader.upload(
                        fileURL: localURL,
                        rootID: currentRootID,
                        path: entry.path,
                        sha256: hash,
                        expectedOriginal: nil,
                        overwrite: true,
                        restore: false,
                        connections: connections
                    ) { [weak self] fraction in
                        self?.backupProgress = BackupProgress(
                            phase: "Uploading",
                            detail: entry.path,
                            completedFiles: 0,
                            totalFiles: 1,
                            fraction: fraction
                        )
                    }
                }

                await loadDirectory(path: currentPath)
                let done = NSAlert()
                done.messageText = "Restore complete"
                done.informativeText = "Restart the app if the restored file or database is already in use."
                done.addButton(withTitle: "OK")
                done.runModal()
            } catch is CancellationError {
                backupProgress = nil
            } catch {
                present(error.localizedDescription)
            }
        }
    }

    private func backupEntryBeforeOverwrite(_ entry: FileEntry) async -> Bool {
        let panel = NSSavePanel()
        panel.title = "Save backup of \(entry.name)"
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = backupEntryName(entry)
        guard panel.runModal() == .OK, let destinationURL = panel.url else {
            return false
        }

        do {
            if entry.isDirectory {
                try await backupEngine.downloadFolderAsZIP(
                    entry: entry,
                    rootID: currentRootID,
                    destinationURL: destinationURL
                ) { [weak self] progress in
                    self?.backupProgress = progress
                }
            } else {
                try await backupEngine.downloadFile(
                    entry: entry,
                    rootID: currentRootID,
                    destinationURL: destinationURL
                ) { [weak self] progress in
                    self?.backupProgress = progress
                }
            }
            return true
        } catch {
            present("Backup failed; restore was cancelled. \(error.localizedDescription)")
            return false
        }
    }

    private func backupEntryName(_ entry: FileEntry) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let timestamp = formatter.string(from: Date())
        let ext = (entry.name as NSString).pathExtension
        let base = (entry.name as NSString).deletingPathExtension
        if entry.isDirectory {
            return "\(entry.name)-backup-\(timestamp).zip"
        }
        return ext.isEmpty
            ? "\(entry.name)-backup-\(timestamp)"
            : "\(base)-backup-\(timestamp).\(ext)"
    }

    func backupContainer() {
        guard let hello else { return }
        let panel = NSSavePanel()
        panel.title = "Save sandbox backup"
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = backupName(appName: hello.appName)
        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }

        isBackupBusy = true
        backupProgress = BackupProgress(
            phase: "Preparing",
            detail: destinationURL.lastPathComponent,
            completedFiles: 0,
            totalFiles: 0,
            fraction: nil
        )

        Task {
            defer {
                isBackupBusy = false
                backupProgress = nil
            }

            do {
                let url = try await backupEngine.backup(hello: hello, destinationURL: destinationURL) { [weak self] progress in
                    self?.backupProgress = progress
                }
                let alert = NSAlert()
                alert.messageText = "Backup complete"
                alert.informativeText = url.path
                alert.addButton(withTitle: "OK")
                alert.runModal()
            } catch is CancellationError {
                backupProgress = nil
            } catch {
                present(error.localizedDescription)
            }
        }
    }

    func restoreBackup() {
        guard let hello else { return }
        guard permissions.canRestore else {
            present("This connection does not have restore permission.")
            return
        }

        let panel = NSOpenPanel()
        panel.title = "Select a .sbbackup directory or its manifest.json"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let selectedURL = panel.url else { return }
        let packageURL = selectedURL.lastPathComponent == "manifest.json"
            ? selectedURL.deletingLastPathComponent()
            : selectedURL

        let manifest: BackupManifest
        do {
            manifest = try BackupEngine.readManifest(at: packageURL)
        } catch {
            present(error.localizedDescription)
            return
        }

        let bundleMismatch = manifest.bundleIdentifier != hello.bundleIdentifier
        let alert = NSAlert()
        alert.messageText = bundleMismatch ? "Restore a different app's backup?" : "Restore this backup?"
        alert.informativeText = bundleMismatch
            ? "Backup bundle: \(manifest.bundleIdentifier)\nCurrent app: \(hello.bundleIdentifier)\n\nFiles will be overwritten, and files absent from the backup will be kept."
            : "Existing files will be overwritten atomically. Files absent from the backup will be kept. Restart the app after restore."
        alert.alertStyle = bundleMismatch ? .critical : .warning
        alert.addButton(withTitle: "Restore")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        isBackupBusy = true
        backupProgress = BackupProgress(
            phase: "Preparing restore",
            detail: packageURL.lastPathComponent,
            completedFiles: 0,
            totalFiles: manifest.entries.filter { !$0.isDirectory }.count,
            fraction: nil
        )

        Task {
            defer {
                isBackupBusy = false
                backupProgress = nil
            }

            do {
                try await backupEngine.restore(
                    packageURL: packageURL,
                    hello: hello,
                    allowDifferentBundle: bundleMismatch
                ) { [weak self] progress in
                    self?.backupProgress = progress
                }
                await loadDirectory(path: "")
                let done = NSAlert()
                done.messageText = "Restore complete"
                done.informativeText = "Terminate and relaunch the app so databases and cached preferences reload correctly."
                done.addButton(withTitle: "OK")
                done.runModal()
            } catch is CancellationError {
                backupProgress = nil
            } catch {
                present(error.localizedDescription)
            }
        }
    }

    private func backupName(appName: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let safeName = appName
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .joined(separator: "-")
        return "\(safeName)-\(formatter.string(from: Date())).sbbackup"
    }

    private func refreshDirectoryMetadata() async throws {
        let request = ListRequest(
            rootID: hello?.roots.first?.id ?? "container",
            path: currentPath
        )
        let frame = try await connections.request(
            operation: .list,
            body: try SandboxJSON.encoder.encode(request)
        )
        let response = try SandboxJSON.decoder.decode(ListResponse.self, from: frame.body)
        entries = response.entries
        totalEntryCount = response.totalCount
        if let currentFile,
           let updated = response.entries.first(where: { $0.path == currentFile.path }) {
            self.currentFile = updated
        }
    }

    private func confirmOverwrite(name: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Replace \(name)?"
        alert.informativeText = "The uploaded file will atomically replace the existing file."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    func sizeText(for entry: FileEntry) -> String {
        if entry.isDirectory {
            return "—"
        }
        return ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)
    }

    func dateText(for entry: FileEntry) -> String {
        guard let modifiedAt = entry.modifiedAt else { return "—" }
        let date = Date(timeIntervalSince1970: modifiedAt)
        return Self.dateFormatter.string(from: date)
    }

    private func loadInitialDirectory() async {
        await loadDirectory(path: "")
        await openLaunchPathIfNeeded()
    }

    private func openLaunchPathIfNeeded() async {
        #if DEBUG
        guard let path = launchOpenPath else { return }
        launchOpenPath = nil
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty else { return }

        let parent = components.dropLast().joined(separator: "/")
        if !parent.isEmpty {
            await loadDirectory(path: parent)
        }
        if let entry = entries.first(where: { $0.path == path }) {
            open(entry)
        }
        #endif
    }

    private func loadDirectory(path: String) async {
        guard isConnected else { return }
        directoryGeneration += 1
        let generation = directoryGeneration
        isLoadingDirectory = true
        defer {
            if generation == directoryGeneration {
                isLoadingDirectory = false
            }
        }

        do {
            let request = ListRequest(rootID: hello?.roots.first?.id ?? "container", path: path)
            let frame = try await connections.request(
                operation: .list,
                body: try SandboxJSON.encoder.encode(request)
            )
            let response = try SandboxJSON.decoder.decode(ListResponse.self, from: frame.body)
            guard generation == directoryGeneration else { return }
            currentPath = response.path
            entries = response.entries
            totalEntryCount = response.totalCount
            currentFile = nil
            preview = .idle
            fileTransferProgress = nil
            draftText = ""
            isTextTruncated = false
            saveMessage = nil
        } catch {
            guard generation == directoryGeneration else { return }
            present(error.localizedDescription)
        }
    }

    private func previewFile(_ entry: FileEntry) async {
        previewGeneration += 1
        let generation = previewGeneration
        currentFile = entry
        fileTransferProgress = nil
        saveMessage = nil
        isTextTruncated = false

        let fileKind = kind(for: entry)
        switch fileKind {
        case .unsupported(let message):
            preview = .unsupported(message)
            return
        case .sqlite:
            await previewSQLite(entry: entry, generation: generation)
            return
        case .text:
            guard entry.size <= 2 * 1024 * 1024 else {
                preview = .failed("Text preview is limited to 2 MB in this milestone.")
                return
            }
        case .image:
            guard entry.size <= 12 * 1024 * 1024 else {
                preview = .failed("Image preview is limited to 12 MB.")
                return
            }
        }

        preview = .loading

        do {
            let data = try await readEntireFile(entry: entry, generation: generation)
            guard generation == previewGeneration else { return }

            switch fileKind {
            case .text:
                let text = try textPreview(from: data, path: entry.path)
                let truncated = entry.size > data.count
                draftText = text
                isTextTruncated = truncated
                preview = .text(text, truncated: truncated)
            case .image:
                guard let image = NSImage(data: data) else {
                    preview = .failed("The file could not be decoded as an image.")
                    return
                }
                preview = .image(image)
            case .sqlite:
                break
            case .unsupported:
                break
            }
        } catch {
            guard generation == previewGeneration else { return }
            preview = .failed(error.localizedDescription)
        }
    }

    private func previewSQLite(entry: FileEntry, generation: Int) async {
        preview = .loading
        let rootID = hello?.roots.first?.id ?? "container"

        do {
            let snapshotRequest = DatabaseSnapshotRequest(rootID: rootID, path: entry.path)
            let frame = try await connections.request(
                operation: .databaseSnapshot,
                body: try SandboxJSON.encoder.encode(snapshotRequest),
                timeout: 60
            )
            let snapshot = try SandboxJSON.decoder.decode(DatabaseSnapshotResponse.self, from: frame.body)
            guard snapshot.size <= 64 * 1024 * 1024 else {
                throw SandboxError(code: "database_too_large", message: "SQLite preview is limited to 64 MB snapshots")
            }

            let data: Data
            do {
                data = try await readRemoteFile(
                    rootID: rootID,
                    path: snapshot.snapshotPath,
                    expectedSize: snapshot.size,
                    cap: snapshot.size,
                    generation: generation
                )
            } catch {
                try? await releaseSnapshot(rootID: rootID, path: snapshot.snapshotPath)
                throw error
            }
            try? await releaseSnapshot(rootID: rootID, path: snapshot.snapshotPath)
            guard generation == previewGeneration else { return }

            let cacheDirectory = try FileManager.default.url(
                for: .cachesDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            ).appendingPathComponent("SandboxExplorer/SQLitePreviews", isDirectory: true)
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            let cacheURL = cacheDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
            try data.write(to: cacheURL, options: .atomic)

            let database = try SQLiteDatabase(url: cacheURL)
            let model = try SQLitePreviewModel(database: database)
            let previousCache = sqliteCacheURL
            sqliteCacheURL = cacheURL
            preview = .sqlite(model)
            if let previousCache {
                try? FileManager.default.removeItem(at: previousCache)
            }
        } catch {
            guard generation == previewGeneration else { return }
            preview = .failed(error.localizedDescription)
        }
    }

    private func releaseSnapshot(rootID: String, path: String) async throws {
        let request = DatabaseReleaseRequest(rootID: rootID, snapshotPath: path)
        _ = try await connections.request(
            operation: .databaseRelease,
            body: try SandboxJSON.encoder.encode(request)
        )
    }

    private func readEntireFile(entry: FileEntry, generation: Int) async throws -> Data {
        let cap: Int64
        switch kind(for: entry) {
        case .text:
            cap = min(entry.size, 512 * 1024)
        case .image:
            cap = entry.size
        case .sqlite, .unsupported:
            cap = 0
        }
        return try await readRemoteFile(
            rootID: hello?.roots.first?.id ?? "container",
            path: entry.path,
            expectedSize: entry.size,
            cap: cap,
            generation: generation
        )
    }

    private func readRemoteFile(
        rootID: String,
        path: String,
        expectedSize: Int64,
        cap: Int64,
        generation: Int
    ) async throws -> Data {
        var data = Data()
        var offset: Int64 = 0
        var totalSize = expectedSize

        while offset < cap {
            if generation != previewGeneration {
                throw CancellationError()
            }

            let length = min(SandboxProtocolConstants.maxChunkSize, Int(cap - offset))
            let request = ReadRequest(
                rootID: rootID,
                path: path,
                offset: offset,
                length: length
            )
            let frame = try await connections.request(
                operation: .read,
                body: try SandboxJSON.encoder.encode(request)
            )
            let chunk = frame.body
            data.append(chunk)
            offset += Int64(chunk.count)

            if let total = frame.header.metadata?[ReadMetadataKey.totalSize], let value = Int64(total) {
                totalSize = value
            }
            let eof = frame.header.metadata?[ReadMetadataKey.eof] == "true"
            let fraction = totalSize > 0 ? Double(offset) / Double(totalSize) : 1
            fileTransferProgress = min(max(fraction, 0), 1)

            if chunk.isEmpty || eof {
                break
            }
        }

        fileTransferProgress = nil
        return data
    }

    private func textPreview(from data: Data, path: String) throws -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        if ext == "plist" {
            let propertyList = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
            let xmlData = try PropertyListSerialization.data(fromPropertyList: propertyList, format: .xml, options: 0)
            if let xml = String(data: xmlData, encoding: .utf8) {
                return xml
            }
        }

        if let text = String(data: data, encoding: .utf8) {
            return text
        }
        if let text = String(data: data, encoding: .utf16) {
            return text
        }
        throw SandboxError(code: "unsupported_text_encoding", message: "The file is not UTF-8 or UTF-16 text.")
    }

    private func kind(for entry: FileEntry) -> FilePreviewKind {
        let ext = (entry.name as NSString).pathExtension.lowercased()
        let textExtensions: Set<String> = [
            "txt", "text", "json", "xml", "plist", "md", "log", "csv", "tsv",
            "swift", "m", "h", "mm", "js", "ts", "html", "css", "yaml", "yml",
            "strings", "entitlements", "xcconfig"
        ]
        let imageExtensions: Set<String> = [
            "png", "jpg", "jpeg", "gif", "heic", "heif", "bmp", "tiff", "tif"
        ]
        let sqliteExtensions: Set<String> = ["sqlite", "sqlite3", "db", "sqlitedb"]

        if sqliteExtensions.contains(ext) {
            return .sqlite
        }
        if textExtensions.contains(ext) {
            return .text
        }
        if imageExtensions.contains(ext) {
            return .image
        }
        return .unsupported("No preview is available for .\(ext.isEmpty ? "unknown" : ext) files.")
    }

    private func bindActiveSession(deviceID: String?) {
        guard boundDeviceID != deviceID else { return }
        boundDeviceID = deviceID
        sessionCancellables.removeAll()
        hasLoadedRoot = false
        resetBrowserState()

        guard let deviceID,
              let session = connections.sessions[deviceID] else {
            connectionState = .idle
            hello = nil
            permissions = .readOnly
            return
        }

        connectionState = session.state
        hello = session.hello
        permissions = session.permissions

        session.$state
            .receive(on: RunLoop.main)
            .sink { [weak self, weak session] state in
                guard let self,
                      let session,
                      self.connections.activeDeviceID == deviceID else { return }

                let wasConnected = self.connectionState.isConnected
                self.connectionState = state
                self.hello = session.hello
                self.permissions = session.permissions

                if state.isConnected && !wasConnected && !self.hasLoadedRoot {
                    self.hasLoadedRoot = true
                    Task { await self.loadInitialDirectory() }
                }

                if state == .disconnected {
                    self.hasLoadedRoot = false
                    self.resetBrowserState()
                }

                if case .failed = state, !wasConnected {
                    self.hasLoadedRoot = false
                }
            }
            .store(in: &sessionCancellables)

        if session.state.isConnected {
            hasLoadedRoot = true
            Task { await loadInitialDirectory() }
        }
    }

    private func resetBrowserState() {
        if let sqliteCacheURL {
            try? FileManager.default.removeItem(at: sqliteCacheURL)
            self.sqliteCacheURL = nil
        }
        entries = []
        currentPath = ""
        totalEntryCount = 0
        currentFile = nil
        preview = .idle
        fileTransferProgress = nil
        isLoadingDirectory = false
        directoryGeneration += 1
        previewGeneration += 1
    }

    private func present(_ message: String) {
        errorMessage = message
        isShowingError = true
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}

private enum FilePreviewKind {
    case text
    case image
    case sqlite
    case unsupported(String)
}
