import XCTest
@testable import SandboxClient
@testable import SandboxProtocol

@MainActor
final class AutomaticRoutingTests: XCTestCase {
    func testFallsBackFromFailedUSBToBonjour() async {
        let registry = DeviceRegistry(autoStart: false, includeLoopback: false)
        let manager = ConnectionManager(registry: registry)
        let usb = device(id: "usb", kind: .usbmuxd)
        let bonjour = device(id: "bonjour", kind: .webSocket)
        var attempted: [String] = []

        manager.transportFactory = { candidate in
            attempted.append(candidate.id)
            if candidate.id == "usb" {
                return MockTransport(
                    connectError: SandboxError(code: "connection_refused", message: "USB app is not listening")
                )
            }
            return MockTransport()
        }

        let succeeded = await manager.connectAutomatically(candidates: [usb, bonjour])

        XCTAssertTrue(succeeded)
        XCTAssertEqual(attempted, ["usb", "bonjour"])
        XCTAssertEqual(manager.activeDeviceID, "bonjour")
        XCTAssertEqual(manager.activeSession?.state, .connected)
        XCTAssertEqual(manager.activeSession?.isAutomaticRoute, true)
        XCTAssertNil(manager.lastRouteReport)
        manager.disconnectAll()
    }

    func testAllRoutesFail() async {
        let registry = DeviceRegistry(autoStart: false, includeLoopback: false)
        let manager = ConnectionManager(registry: registry)
        let usb = device(id: "usb", kind: .usbmuxd)
        let bonjour = device(id: "bonjour", kind: .webSocket)
        var attempted: [String] = []

        manager.transportFactory = { candidate in
            attempted.append(candidate.id)
            return MockTransport(
                connectError: SandboxError(code: "timeout", message: "No response")
            )
        }

        let succeeded = await manager.connectAutomatically(candidates: [usb, bonjour])

        XCTAssertFalse(succeeded)
        XCTAssertEqual(attempted, ["usb", "bonjour"])
        XCTAssertNotNil(manager.lastRouteReport)
        XCTAssertEqual(manager.activeDeviceID, "bonjour")
        XCTAssertEqual(manager.activeSession?.state, .failed("所有 2 个候选通道均无法连接。"))
        XCTAssertEqual(manager.activeSession?.shouldReconnect, false)
    }

    private func device(id: String, kind: SandboxTransportKind) -> SandboxDevice {
        let endpoint: SandboxEndpoint
        switch kind {
        case .usbmuxd:
            endpoint = .usbmuxd(deviceID: 1, port: 47823)
        case .webSocket:
            endpoint = .bonjour(
                BonjourServiceIdentity(name: id, type: "_boxpier._tcp", domain: "local.")
            )
        case .tcp:
            endpoint = .tcp(host: "127.0.0.1", port: 47824)
        }
        return SandboxDevice(id: id, name: id, kind: kind, endpoint: endpoint)
    }
}

private final class MockTransport: SandboxTransport {
    var onDisconnected: ((Error?) -> Void)?
    private let connectError: Error?

    init(connectError: Error? = nil) {
        self.connectError = connectError
    }

    func connect(to endpoint: SandboxEndpoint) async throws {
        if let connectError {
            throw connectError
        }
    }

    func request(
        _ operation: WireOperation,
        body: Data,
        metadata: [String: String]?,
        timeout: TimeInterval
    ) async throws -> WireFrame {
        switch operation {
        case .hello:
            let response = HelloResponse(
                appName: "Mock",
                bundleIdentifier: "com.example.mock",
                appVersion: "1",
                buildNumber: "1",
                platform: "macOS",
                systemVersion: "test",
                roots: [RootInfo(id: "container", displayName: "Container")]
            )
            return try frame(operation: operation, body: SandboxJSON.encoder.encode(response))
        case .auth:
            let response = AuthResponse(sessionID: "mock-session")
            return try frame(operation: operation, body: SandboxJSON.encoder.encode(response))
        default:
            throw SandboxError(code: "unexpected_operation", message: "Unexpected operation")
        }
    }

    func disconnect() {}

    private func frame(operation: WireOperation, body: Data) throws -> WireFrame {
        WireFrame(
            header: WireHeader(requestID: 1, operation: operation, kind: .response),
            body: body
        )
    }
}
