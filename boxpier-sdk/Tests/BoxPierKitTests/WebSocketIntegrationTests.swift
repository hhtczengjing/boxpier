import XCTest
import Darwin
import CryptoKit
@testable import SandboxExplorer
@testable import SandboxClient
@testable import SandboxBackup
@testable import SandboxProtocol
import ZIPFoundation

final class WebSocketIntegrationTests: XCTestCase {
    @MainActor
    func testWebSocketPingHelloAuthListAndRead() async throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("WebSocketIntegration-\(UUID().uuidString)", isDirectory: true)
        let rootDirectory = temporaryDirectory.appendingPathComponent("Container", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        try Data("websocket works".utf8).write(
            to: rootDirectory.appendingPathComponent("message.txt")
        )
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let root = SandboxRoot(id: "container", displayName: "Container", url: rootDirectory)
        let fileSystem = SandboxFileSystem(roots: [root])
        let port = try freeLoopbackPort()
        let server = SandboxServer(
            configuration: SandboxServer.Configuration(
                port: port,
                webSocketPort: port,
                bonjourEnabled: false,
                token: "ws-token",
                permissions: .fullAccess,
                fileSystem: fileSystem
            )
        )
        try await startWebSocket(server: server)
        defer { server.stop() }

        let client = WebSocketTransport()
        defer { client.disconnect() }
        try await client.connect(to: .tcp(host: "127.0.0.1", port: port))
        try await client.ping()

        let helloFrame = try await client.request(
            .hello,
            body: try SandboxJSON.encoder.encode(
                HelloRequest(clientName: "WebSocketTest", clientVersion: "1")
            )
        )
        let hello = try SandboxJSON.decoder.decode(HelloResponse.self, from: helloFrame.body)
        XCTAssertEqual(hello.roots.first?.id, "container")

        let authFrame = try await client.request(
            .auth,
            body: try SandboxJSON.encoder.encode(AuthRequest(token: "ws-token"))
        )
        let auth = try SandboxJSON.decoder.decode(AuthResponse.self, from: authFrame.body)
        XCTAssertFalse(auth.sessionID.isEmpty)
        XCTAssertEqual(auth.permissions, .fullAccess)

        let listFrame = try await client.request(
            .list,
            body: try SandboxJSON.encoder.encode(ListRequest(path: ""))
        )
        let list = try SandboxJSON.decoder.decode(ListResponse.self, from: listFrame.body)
        XCTAssertEqual(list.entries.map(\.name), ["message.txt"])

        let readFrame = try await client.request(
            .read,
            body: try SandboxJSON.encoder.encode(ReadRequest(path: "message.txt"))
        )
        XCTAssertEqual(String(data: readFrame.body, encoding: .utf8), "websocket works")

        let registry = DeviceRegistry(autoStart: false, includeLoopback: false)
        let manager = ConnectionManager(registry: registry, pairingToken: "ws-token")
        let usb = SandboxDevice(
            id: "missing-usb",
            name: "Missing USB",
            kind: .usbmuxd,
            endpoint: .usbmuxd(deviceID: 999_999, port: port)
        )
        let webSocket = SandboxDevice(
            id: "local-websocket",
            name: "Local WebSocket",
            kind: .webSocket,
            endpoint: .tcp(host: "127.0.0.1", port: port)
        )
        let connected = await manager.connectAutomatically(candidates: [usb, webSocket])
        XCTAssertTrue(connected)
        XCTAssertEqual(manager.activeDeviceID, "local-websocket")

        let uploadData = Data("atomic upload works".utf8)
        let uploadHash = SHA256.hash(data: uploadData).map { String(format: "%02x", $0) }.joined()
        let beginRequest = UploadBeginRequest(
            path: "Uploads/nested/upload.txt",
            expectedSize: Int64(uploadData.count),
            sha256: uploadHash,
            createParentDirectories: true
        )
        let beginFrame = try await manager.request(
            operation: .uploadBegin,
            body: SandboxJSON.encoder.encode(beginRequest)
        )
        let begin = try SandboxJSON.decoder.decode(UploadBeginResponse.self, from: beginFrame.body)
        _ = try await manager.request(
            operation: .uploadChunk,
            body: uploadData,
            metadata: [
                UploadChunkMetadata.uploadID: begin.uploadID,
                UploadChunkMetadata.offset: "0"
            ]
        )
        let commitRequest = UploadCommitRequest(uploadID: begin.uploadID)
        let commitFrame = try await manager.request(
            operation: .uploadCommit,
            body: SandboxJSON.encoder.encode(commitRequest)
        )
        let commit = try SandboxJSON.decoder.decode(UploadCommitResponse.self, from: commitFrame.body)
        XCTAssertEqual(commit.path, "Uploads/nested/upload.txt")

        let readUploadFrame = try await manager.request(
            operation: .read,
            body: SandboxJSON.encoder.encode(
                ReadRequest(path: "Uploads/nested/upload.txt")
            )
        )
        XCTAssertEqual(String(data: readUploadFrame.body, encoding: .utf8), "atomic upload works")

        let backupURL = temporaryDirectory.appendingPathComponent("integration.sbbackup")
        let backupEngine = BackupEngine(connections: manager)
        _ = try await backupEngine.backup(hello: hello, destinationURL: backupURL) { _ in }
        let manifest = try BackupEngine.readManifest(at: backupURL)
        XCTAssertTrue(manifest.entries.contains { $0.path == "message.txt" })

        try await FileUploader.upload(
            data: Data("changed after backup".utf8),
            path: "message.txt",
            restore: false,
            connections: manager
        )
        try await backupEngine.restore(
            packageURL: backupURL,
            hello: hello,
            allowDifferentBundle: false
        ) { _ in }

        let restoredFrame = try await manager.request(
            operation: .read,
            body: SandboxJSON.encoder.encode(ReadRequest(path: "message.txt"))
        )
        XCTAssertEqual(String(data: restoredFrame.body, encoding: .utf8), "websocket works")

        try await FileUploader.upload(
            data: Data("stale file".utf8),
            path: "Uploads/nested/stale.txt",
            restore: false,
            connections: manager
        )
        let replacementFolder = temporaryDirectory.appendingPathComponent("replacement-folder")
        try FileManager.default.createDirectory(at: replacementFolder, withIntermediateDirectories: true)
        try Data("from replacement folder".utf8).write(
            to: replacementFolder.appendingPathComponent("new.txt")
        )
        let targetFolder = FileEntry(
            name: "nested",
            path: "Uploads/nested",
            isDirectory: true,
            isSymlink: false,
            size: 0,
            modifiedAt: nil
        )
        try await backupEngine.restoreFolder(
            localFolderURL: replacementFolder,
            targetEntry: targetFolder,
            rootID: "container"
        ) { _ in }

        let newFileFrame = try await manager.request(
            operation: .read,
            body: SandboxJSON.encoder.encode(ReadRequest(path: "Uploads/nested/new.txt"))
        )
        XCTAssertEqual(String(data: newFileFrame.body, encoding: .utf8), "from replacement folder")

        do {
            _ = try await manager.request(
                operation: .read,
                body: SandboxJSON.encoder.encode(ReadRequest(path: "Uploads/nested/stale.txt"))
            )
            XCTFail("Stale file should be removed by folder replacement")
        } catch let error as SandboxError {
            XCTAssertEqual(error.code, "not_found")
        }

        let downloadedZIP = temporaryDirectory.appendingPathComponent("downloaded-folder.zip")
        try await backupEngine.downloadFolderAsZIP(
            entry: targetFolder,
            rootID: "container",
            destinationURL: downloadedZIP
        ) { _ in }
        let archive = try Archive(url: downloadedZIP, accessMode: .read)
        XCTAssertTrue(archive.contains { $0.path.hasSuffix("nested/new.txt") })

        manager.disconnectAll()
    }

    func testOptionalExternalWebSocketServer() async throws {
        guard let portString = ProcessInfo.processInfo.environment["SDE_EXTERNAL_WS_PORT"],
              let port = UInt16(portString) else {
            throw XCTSkip("Set SDE_EXTERNAL_WS_PORT to run against a live sample app")
        }
        let token = ProcessInfo.processInfo.environment["SDE_EXTERNAL_TOKEN"] ?? "debug-token"

        let client = WebSocketTransport()
        defer { client.disconnect() }
        try await client.connect(to: .tcp(host: "127.0.0.1", port: port))
        try await client.ping()

        let helloFrame = try await client.request(
            .hello,
            body: try SandboxJSON.encoder.encode(
                HelloRequest(clientName: "ExternalWebSocketSmoke", clientVersion: "1")
            )
        )
        let hello = try SandboxJSON.decoder.decode(HelloResponse.self, from: helloFrame.body)
        XCTAssertFalse(hello.bundleIdentifier.isEmpty)

        let authFrame = try await client.request(
            .auth,
            body: try SandboxJSON.encoder.encode(AuthRequest(token: token))
        )
        _ = try SandboxJSON.decoder.decode(AuthResponse.self, from: authFrame.body)

        let listFrame = try await client.request(
            .list,
            body: try SandboxJSON.encoder.encode(ListRequest(path: "Documents"))
        )
        let list = try SandboxJSON.decoder.decode(ListResponse.self, from: listFrame.body)
        XCTAssertTrue(list.entries.contains { $0.name == "welcome.txt" })
    }

    private func startWebSocket(server: SandboxServer) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            server.startWebSocket { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    private func freeLoopbackPort() throws -> UInt16 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw SandboxError(code: "socket_error", message: "Unable to allocate a test port")
        }
        defer { close(descriptor) }

        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0

        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            throw SandboxError(code: "socket_error", message: "Unable to bind a test port")
        }

        var actualAddress = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &actualAddress) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(descriptor, $0, &length)
            }
        }
        guard nameResult == 0 else {
            throw SandboxError(code: "socket_error", message: "Unable to read the test port")
        }
        return UInt16(bigEndian: actualAddress.sin_port)
    }
}
