import SwiftUI
import SandboxClient
import SandboxProtocol

struct ContentView: View {
    @StateObject private var model = BrowserModel()

    var body: some View {
        VStack(spacing: 0) {
            connectionBar
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            Divider()

            if model.isConnected {
                browserView
            } else {
                disconnectedView
            }
        }
        .frame(minWidth: 980, minHeight: 620)
        .alert("BoxPier", isPresented: $model.isShowingError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "Unknown error")
        }
        .onChange(of: model.selectedDeviceID) { _ in
            model.selectionDidChange()
        }
    }

    private var connectionBar: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(model.isConnected ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
            Text(model.connectionStatus)
                .font(.system(.callout, design: .monospaced))
                .lineLimit(1)

            if !model.isConnected {
                Picker("Device", selection: $model.selectedDeviceID) {
                    Text("自动：USB 优先").tag(Optional(DeviceSelectionPolicy.automaticDeviceID))
                    ForEach(model.devices) { device in
                        Text(device.name).tag(Optional(device.id))
                    }
                }
                .frame(width: 230)
                .disabled(model.isConnecting)

                Button("Connect") { model.connectSelectedDevice() }
                    .disabled(model.isConnecting || model.resolvedDeviceID == nil)
                    .help(model.preferredDeviceName.map { "Preferred route: \($0)" } ?? "No preferred device")

                Button("Simulator") { model.connectSimulator() }
                    .disabled(model.isConnecting)

                SecureField("Pairing token", text: $model.token)
                    .frame(width: 150)
                    .disabled(model.isConnecting)

                if !model.connections.sessions.isEmpty {
                    SessionsMenu(manager: model.connections, onActivate: { model.activateSession(deviceID: $0) })
                }
            } else {
                Text(model.appTitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                SessionsMenu(manager: model.connections, onActivate: { model.activateSession(deviceID: $0) })
                Button("Disconnect") { model.disconnect() }
            }

            if !model.isConnected {
                Spacer()
                if model.isConnecting {
                    ProgressView()
                        .controlSize(.small)
                }
                Text("Port \(model.port)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var browserView: some View {
        VStack(spacing: 0) {
            HSplitView {
                VStack(spacing: 0) {
                    pathBar
                    Divider()
                    fileList
                }
                .frame(minWidth: 360, idealWidth: 440)

                detailView
                    .frame(minWidth: 480)
            }

            if let progress = model.backupProgress {
                Divider()
                HStack(spacing: 10) {
                    Text(progress.phase)
                        .font(.caption.bold())
                    Text(progress.detail)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text("\(progress.completedFiles)/\(progress.totalFiles)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if let fraction = progress.fraction {
                        ProgressView(value: fraction)
                            .frame(width: 160)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.thinMaterial)
            }
        }
    }

    private var pathBar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    Button {
                        model.navigateToCrumb(index: nil)
                    } label: {
                        Label(model.rootDisplayName, systemImage: "internaldrive")
                            .lineLimit(1)
                    }

                    ForEach(Array(model.pathComponents.enumerated()), id: \.offset) { index, component in
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Button(component) {
                            model.navigateToCrumb(index: index)
                        }
                        .fontWeight(index == model.pathComponents.count - 1 ? .semibold : .regular)
                        .lineLimit(1)
                    }
                }
                .font(.callout)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)

            if model.isLoadingDirectory || model.isUploadingFile {
                ProgressView()
                    .controlSize(.small)
            }

            Menu {
                Button("Backup All Roots") { model.backupContainer() }
                    .disabled(model.isBackupBusy)
                Button("Restore Backup…") { model.restoreBackup() }
                    .disabled(model.isBackupBusy || !model.permissions.canRestore)
            } label: {
                Image(systemName: "archivebox")
            }
            .disabled(model.isBackupBusy)
            .help("Backup or restore sandbox data")

            if model.permissions.canWrite {
                Button {
                    model.uploadFile()
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(model.isUploadingFile || model.isBackupBusy)
                .help("Upload and replace a file")
            }

            Button {
                model.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("Refresh")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var fileList: some View {
        List(model.entries) { entry in
            Button {
                model.open(entry)
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: iconName(for: entry))
                        .foregroundStyle(entry.isDirectory ? Color.accentColor : Color.secondary)
                        .frame(width: 18)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(entry.name)
                                .lineLimit(1)
                            if entry.isSymlink {
                                Image(systemName: "link")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text(model.dateText(for: entry))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }

                    Spacer(minLength: 8)
                    Text(model.sizeText(for: entry))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
                .padding(.vertical, 2)
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button(entry.isDirectory ? "Download as ZIP…" : "Download…") {
                    model.downloadEntry(entry)
                }
                .disabled(model.isBackupBusy)

                Button("Restore from Local…") {
                    model.restoreEntryFromLocal(entry)
                }
                .disabled(
                    model.isBackupBusy
                    || !model.permissions.canWrite
                    || (entry.isDirectory && !model.permissions.canRestore)
                )
            }
        }
        .overlay {
            if model.entries.isEmpty && !model.isLoadingDirectory {
                Text("Empty directory")
                    .foregroundStyle(.secondary)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if model.totalEntryCount > model.entries.count {
                Text("Showing \(model.entries.count) of \(model.totalEntryCount) items. Pagination comes next.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(.thinMaterial)
            }
        }
    }

    @ViewBuilder
    private var detailView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if let file = model.currentFile {
                    Image(systemName: iconName(for: file))
                    Text(file.name)
                        .font(.headline)
                        .lineLimit(1)
                    Text(model.sizeText(for: file))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text("Preview")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if let saveMessage = model.saveMessage {
                    Text(saveMessage)
                        .font(.caption)
                        .foregroundStyle(.green)
                }

                if model.isTextPreview && model.permissions.canWrite {
                    Button("Save") { model.saveText() }
                        .disabled(!model.canSaveText)
                }

                if let progress = model.fileTransferProgress {
                    ProgressView(value: progress)
                        .frame(width: 120)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()

            previewContent
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    @ViewBuilder
    private var previewContent: some View {
        switch model.preview {
        case .idle:
            VStack(spacing: 12) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 44))
                    .foregroundStyle(.tertiary)
                Text("Select a file to preview")
                    .foregroundStyle(.secondary)
                Text("Click a directory to open it.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .loading:
            ProgressView("Reading file…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .text(let text, let truncated):
            VStack(spacing: 0) {
                if truncated {
                    Label("Preview truncated at 512 KB", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.12))
                }
                if model.permissions.canWrite && !truncated {
                    TextEditor(text: $model.draftText)
                        .font(.system(.caption, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .padding(8)
                } else {
                    ScrollView([.horizontal, .vertical]) {
                        Text(text)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .padding(12)
                    }
                }
            }

        case .image(let image):
            GeometryReader { geometry in
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .padding(16)
            }

        case .sqlite(let sqliteModel):
            SQLitePreviewView(model: sqliteModel)

        case .unsupported(let message):
            VStack(spacing: 12) {
                Image(systemName: "doc.questionmark")
                    .font(.system(size: 42))
                    .foregroundStyle(.tertiary)
                Text(message)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .failed(let message):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 40))
                    .foregroundStyle(.orange)
                Text(message)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var disconnectedView: some View {
        VStack(spacing: 18) {
            Image(systemName: "externaldrive.connected.to.line.below")
                .font(.system(size: 56))
                .foregroundStyle(.tertiary)

            Text("Connect to the sample app")
                .font(.title2.bold())

            VStack(alignment: .leading, spacing: 8) {
                Text("USB: launch the iOS sample, keep it in the foreground, then select the USB device.")
                Text("Wi-Fi: allow Local Network access and select the advertised Bonjour service.")
                Text("Simulator: run the sample and choose either loopback transport.")
                Text("The default sample pairing token is `debug-token`.")
                if let status = model.registry.bonjourStatus {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: 520, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(30)
    }

    private func iconName(for entry: FileEntry) -> String {
        if entry.isDirectory {
            return "folder.fill"
        }
        let ext = (entry.name as NSString).pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "gif", "heic", "heif", "bmp", "tiff", "tif"].contains(ext) {
            return "photo"
        }
        if ["sqlite", "sqlite3", "db"].contains(ext) {
            return "cylinder"
        }
        if ["json", "plist", "xml", "yaml", "yml"].contains(ext) {
            return "curlybraces"
        }
        if ["txt", "md", "log", "swift", "m", "h"].contains(ext) {
            return "doc.text"
        }
        return "doc"
    }
}

private struct SQLitePreviewView: View {
    @ObservedObject var model: SQLitePreviewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("Table", selection: Binding(
                    get: { model.selectedTable ?? "" },
                    set: { table in try? model.selectTable(table) }
                )) {
                    ForEach(model.tables, id: \.self) { table in
                        Text(table).tag(table)
                    }
                }
                .frame(width: 260)

                Text("\(model.rows.count) rows (limit 200)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            Divider()

            if let error = model.errorMessage {
                Text(error)
                    .foregroundStyle(.red)
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.columns.isEmpty {
                Text("No tables or columns")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 0) {
                            ForEach(Array(model.columns.enumerated()), id: \.offset) { _, column in
                                Text(column)
                                    .font(.caption.bold().monospaced())
                                    .frame(width: 180, alignment: .leading)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                            }
                        }
                        .background(Color(nsColor: .controlBackgroundColor))

                        ForEach(model.rows) { row in
                            HStack(spacing: 0) {
                                ForEach(Array(model.columns.enumerated()), id: \.offset) { index, _ in
                                    Text(index < row.values.count ? row.values[index] : "")
                                        .font(.caption.monospaced())
                                        .lineLimit(2)
                                        .textSelection(.enabled)
                                        .frame(width: 180, alignment: .leading)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                }
                            }
                            .background(row.id.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.04))
                        }
                    }
                }
            }
        }
    }
}

private struct SessionsMenu: View {
    @ObservedObject var manager: ConnectionManager
    let onActivate: (String) -> Void

    var body: some View {
        let sessions = manager.sessions.values.sorted { $0.deviceID < $1.deviceID }
        Menu("Sessions (\(sessions.count))") {
            ForEach(sessions) { session in
                SessionMenuEntry(
                    session: session,
                    manager: manager,
                    onActivate: onActivate
                )
            }
        }
    }
}

private struct SessionMenuEntry: View {
    @ObservedObject var session: DeviceSession
    let manager: ConnectionManager
    let onActivate: (String) -> Void

    var body: some View {
        let displayName = manager.registry.device(id: session.deviceID)?.name ?? session.deviceID
        Button {
            onActivate(session.deviceID)
        } label: {
            Text("\(displayName) • \(session.state.displayText)")
        }
        Button("Disconnect \(displayName)") {
            manager.disconnect(deviceID: session.deviceID)
        }
        Divider()
    }
}
