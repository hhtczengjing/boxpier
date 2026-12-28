import XCTest
@testable import SandboxClient
@testable import SandboxProtocol

final class ConnectionPolicyTests: XCTestCase {
    func testReconnectBackoffIsExponentialAndCapped() {
        let policy = ReconnectPolicy(baseDelay: 0.5, maximumDelay: 4)

        XCTAssertEqual(policy.delay(for: 1), 0.5)
        XCTAssertEqual(policy.delay(for: 2), 1.0)
        XCTAssertEqual(policy.delay(for: 3), 2.0)
        XCTAssertEqual(policy.delay(for: 4), 4.0)
        XCTAssertEqual(policy.delay(for: 10), 4.0)
    }

    func testPermissionsFilterRoots() {
        let permissions = SandboxPermissions(
            canRead: true,
            canWrite: false,
            canRestore: false,
            allowedRootIDs: ["container"]
        )

        XCTAssertTrue(permissions.allows(rootID: "container"))
        XCTAssertFalse(permissions.allows(rootID: "appGroup.group.example"))
        XCTAssertFalse(permissions.canWrite)
        XCTAssertFalse(permissions.canRestore)
    }

    func testAutomaticSelectionPrefersUSBThenBonjourThenLoopback() {
        let loopback = SandboxDevice(
            id: "simulator-loopback",
            name: "Simulator WebSocket",
            kind: .webSocket,
            endpoint: .tcp(host: "127.0.0.1", port: 47824)
        )
        let bonjour = SandboxDevice(
            id: "bonjour:iphone",
            name: "iPhone Bonjour",
            kind: .webSocket,
            endpoint: .bonjour(
                BonjourServiceIdentity(
                    name: "iPhone",
                    type: "_boxpier._tcp",
                    domain: "local."
                )
            )
        )
        let usb = SandboxDevice(
            id: "usbmuxd:udid",
            name: "iPhone USB",
            kind: .usbmuxd,
            endpoint: .usbmuxd(deviceID: 7, port: 47823)
        )

        XCTAssertEqual(
            DeviceSelectionPolicy.preferredDevice(in: [loopback, bonjour, usb])?.id,
            usb.id
        )
        XCTAssertEqual(
            DeviceSelectionPolicy.preferredDevice(in: [loopback, bonjour])?.id,
            bonjour.id
        )
        XCTAssertEqual(
            DeviceSelectionPolicy.preferredDevice(in: [loopback])?.id,
            loopback.id
        )
    }

    @MainActor
    func testManagerTracksMultipleDeviceSessions() {
        let registry = DeviceRegistry(autoStart: false, includeLoopback: false)
        let manager = ConnectionManager(registry: registry)

        let first = manager.session(for: "usb:one")
        let second = manager.session(for: "bonjour:two")
        manager.activate(deviceID: first.deviceID)

        XCTAssertEqual(manager.activeDeviceID, "usb:one")
        XCTAssertEqual(manager.activeSession?.deviceID, "usb:one")
        XCTAssertTrue(manager.sessions["bonjour:two"] === second)
        XCTAssertEqual(second.state, .idle)

        manager.disconnect(deviceID: first.deviceID)
        XCTAssertEqual(first.state, .disconnected)
        XCTAssertFalse(first.shouldReconnect)
    }
}
