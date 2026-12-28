import XCTest
import Darwin
@testable import SandboxExplorer
@testable import SandboxClient
@testable import SandboxProtocol

final class PeertalkIntegrationTests: XCTestCase {
    func testHelloAuthListAndReadOverLoopback() async throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PeertalkIntegration-\(UUID().uuidString)", isDirectory: true)
        let rootDirectory = temporaryDirectory.appendingPathComponent("Container", isDirectory: true)
        try FileManager.default.createDirectory(
            at: rootDirectory.appendingPathComponent("Documents", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Data("peertalk works".utf8).write(
            to: rootDirectory.appendingPathComponent("Documents/message.txt")
        )
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let root = SandboxRoot(id: "container", displayName: "Container", url: rootDirectory)
        let fileSystem = SandboxFileSystem(roots: [root])
        let port = try freeLoopbackPort()
        let server = SandboxServer(
            configuration: SandboxServer.Configuration(
                port: port,
                token: "integration-token",
                fileSystem: fileSystem
            )
        )
        try await start(server: server)
        defer { server.stop() }

        let client = PeertalkTransport()
        defer { client.disconnect() }
        try await client.connect(to: .tcp(host: "127.0.0.1", port: port))

        let helloFrame = try await client.request(
            .hello,
            body: try SandboxJSON.encoder.encode(
                HelloRequest(clientName: "IntegrationTest", clientVersion: "1")
            )
        )
        let hello = try SandboxJSON.decoder.decode(HelloResponse.self, from: helloFrame.body)
        XCTAssertEqual(hello.bundleIdentifier, Bundle.main.bundleIdentifier)
        XCTAssertEqual(hello.roots.first?.id, "container")

        do {
            _ = try await client.request(
                .list,
                body: try SandboxJSON.encoder.encode(ListRequest())
            )
            XCTFail("List should require authentication")
        } catch let error as SandboxError {
            XCTAssertEqual(error.code, "unauthorized")
        }

        let authFrame = try await client.request(
            .auth,
            body: try SandboxJSON.encoder.encode(AuthRequest(token: "integration-token"))
        )
        let auth = try SandboxJSON.decoder.decode(AuthResponse.self, from: authFrame.body)
        XCTAssertTrue(auth.authenticated)

        let listFrame = try await client.request(
            .list,
            body: try SandboxJSON.encoder.encode(ListRequest(path: "Documents"))
        )
        let list = try SandboxJSON.decoder.decode(ListResponse.self, from: listFrame.body)
        XCTAssertEqual(list.entries.map(\.name), ["message.txt"])

        let readFrame = try await client.request(
            .read,
            body: try SandboxJSON.encoder.encode(
                ReadRequest(path: "Documents/message.txt", offset: 0, length: 64)
            )
        )
        XCTAssertEqual(String(data: readFrame.body, encoding: .utf8), "peertalk works")
        XCTAssertEqual(readFrame.header.metadata?[ReadMetadataKey.eof], "true")
    }

    func testOptionalExternalServer() async throws {
        guard let portString = ProcessInfo.processInfo.environment["SDE_EXTERNAL_PORT"],
              let port = UInt16(portString) else {
            throw XCTSkip("Set SDE_EXTERNAL_PORT to run against a live sample app")
        }
        let token = ProcessInfo.processInfo.environment["SDE_EXTERNAL_TOKEN"] ?? "debug-token"

        let client = PeertalkTransport()
        defer { client.disconnect() }
        try await client.connect(to: .tcp(host: "127.0.0.1", port: port))

        let helloFrame = try await client.request(
            .hello,
            body: try SandboxJSON.encoder.encode(
                HelloRequest(clientName: "ExternalSmokeTest", clientVersion: "1")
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

        let readFrame = try await client.request(
            .read,
            body: try SandboxJSON.encoder.encode(
                ReadRequest(path: "Documents/welcome.txt", offset: 0, length: 256 * 1024)
            )
        )
        XCTAssertTrue(String(data: readFrame.body, encoding: .utf8)?.contains("BoxPier") == true)
    }

    private func start(server: SandboxServer) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            server.start { error in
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
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.bind(descriptor, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            throw SandboxError(code: "socket_error", message: "Unable to bind a test port")
        }

        var actualAddress = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &actualAddress) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                getsockname(descriptor, sockaddrPointer, &length)
            }
        }
        guard nameResult == 0 else {
            throw SandboxError(code: "socket_error", message: "Unable to read the test port")
        }
        return UInt16(bigEndian: actualAddress.sin_port)
    }
}
