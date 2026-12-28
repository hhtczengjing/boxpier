import Foundation

public enum SandboxTransportKind: String, Codable, Sendable {
    case usbmuxd
    case tcp
    case webSocket
}

public struct BonjourServiceIdentity: Hashable, Sendable {
    public let name: String
    public let type: String
    public let domain: String

    public init(name: String, type: String, domain: String) {
        self.name = name
        self.type = type
        self.domain = domain
    }
}

public enum SandboxEndpoint: Equatable, Sendable {
    case usbmuxd(deviceID: Int, port: UInt16)
    case tcp(host: String, port: UInt16)
    case bonjour(BonjourServiceIdentity)
}

public struct SandboxDevice: Identifiable, Equatable, Sendable {
    public let id: String
    public var name: String
    public let kind: SandboxTransportKind
    public var endpoint: SandboxEndpoint
    public var metadata: [String: String]

    public init(
        id: String,
        name: String,
        kind: SandboxTransportKind,
        endpoint: SandboxEndpoint,
        metadata: [String: String] = [:]
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.endpoint = endpoint
        self.metadata = metadata
    }
}

public enum DeviceSelectionPolicy {
    public static let automaticDeviceID = "automatic"

    /// USB first, then Bonjour, then simulator loopback. Manual selection can
    /// always override this policy in the UI.
    public static func rankedDevices(in devices: [SandboxDevice]) -> [SandboxDevice] {
        let usb = devices
            .filter { $0.kind == .usbmuxd }
            .sorted { $0.name < $1.name }
        let bonjour = devices
            .filter {
                if case .bonjour = $0.endpoint { return true }
                return false
            }
            .sorted { $0.name < $1.name }
        let simulator = devices.filter { $0.id == "simulator-loopback" }
        let otherTCP = devices
            .filter { $0.kind == .tcp && $0.id != "simulator-loopback" }
            .sorted { $0.name < $1.name }
        return usb + bonjour + simulator + otherTCP
    }

    public static func preferredDevice(in devices: [SandboxDevice]) -> SandboxDevice? {
        rankedDevices(in: devices).first
    }
}

public enum SandboxConnectionState: Equatable, Sendable {
    case idle
    case connecting
    case authenticating
    case connected
    case reconnecting(attempt: Int)
    case waitingForDevice
    case failed(String)
    case disconnected

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var isBusy: Bool {
        switch self {
        case .connecting, .authenticating, .reconnecting:
            return true
        default:
            return false
        }
    }

    public var displayText: String {
        switch self {
        case .idle:
            return "Not connected"
        case .connecting:
            return "Connecting…"
        case .authenticating:
            return "Authenticating…"
        case .connected:
            return "Connected"
        case .reconnecting(let attempt):
            return "Reconnecting (\(attempt))…"
        case .waitingForDevice:
            return "Waiting for device…"
        case .failed(let message):
            return "Failed: \(message)"
        case .disconnected:
            return "Disconnected"
        }
    }
}

public struct ReconnectPolicy: Equatable, Sendable {
    public var maximumAttempts: Int
    public var baseDelay: TimeInterval
    public var maximumDelay: TimeInterval

    public init(
        maximumAttempts: Int = 6,
        baseDelay: TimeInterval = 0.5,
        maximumDelay: TimeInterval = 8
    ) {
        self.maximumAttempts = maximumAttempts
        self.baseDelay = baseDelay
        self.maximumDelay = maximumDelay
    }

    public func delay(for attempt: Int) -> TimeInterval {
        guard attempt > 1 else { return baseDelay }
        let exponent = min(attempt - 1, 10)
        return min(maximumDelay, baseDelay * pow(2, Double(exponent)))
    }
}
