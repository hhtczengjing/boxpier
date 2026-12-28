import Foundation
import Combine
import Network
import Peertalk
import SandboxProtocol

public final class DeviceRegistry: NSObject, ObservableObject, @unchecked Sendable {
    @Published public private(set) var devices: [SandboxDevice] = []
    @Published public private(set) var bonjourStatus: String?

    private let includeLoopback: Bool
    private var usbDevices: [String: SandboxDevice] = [:]
    private var bonjourDevices: [String: SandboxDevice] = [:]
    private var notificationObservers: [NSObjectProtocol] = []
    private var browser: NWBrowser?

    public init(autoStart: Bool = true, includeLoopback: Bool = true) {
        #if os(macOS)
        self.includeLoopback = includeLoopback
        #else
        self.includeLoopback = false
        #endif
        super.init()
        if autoStart {
            start()
        }
    }

    public func start() {
        startUSBMuxNotifications()
        startBonjourBrowser()
        emitDevices()
    }

    public var preferredDevice: SandboxDevice? {
        DeviceSelectionPolicy.preferredDevice(in: devices)
    }

    public func device(id: String) -> SandboxDevice? {
        devices.first { $0.id == id }
    }

    public func restartBonjourBrowser() {
        browser?.cancel()
        browser = nil
        bonjourDevices.removeAll()
        emitDevices()
        startBonjourBrowser()
    }

    private func startUSBMuxNotifications() {
        let center = NotificationCenter.default
        let attachName = Notification.Name("PTUSBDeviceDidAttachNotification")
        let detachName = Notification.Name("PTUSBDeviceDidDetachNotification")

        let attach = center.addObserver(forName: attachName, object: nil, queue: .main) { [weak self] note in
            guard let self,
                  let deviceID = note.userInfo?["DeviceID"] as? NSNumber else { return }
            let properties = note.userInfo?["Properties"] as? [String: Any]
            let serial = properties?["SerialNumber"] as? String
            let numericID = deviceID.intValue
            let stableID = Self.usbStableID(serial: serial, deviceID: numericID)
            let displaySerial = (serial?.isEmpty == false) ? serial! : "Unknown"
            let name = displaySerial == "Unknown"
                ? "USB Device \(numericID)"
                : "USB • \(displaySerial.suffix(12))"

            let device = SandboxDevice(
                id: stableID,
                name: name,
                kind: .usbmuxd,
                endpoint: .usbmuxd(
                    deviceID: numericID,
                    port: SandboxProtocolConstants.defaultPort
                ),
                metadata: [
                    "deviceID": String(numericID),
                    "serialNumber": displaySerial
                ]
            )
            self.usbDevices[stableID] = device
            self.emitDevices()
        }

        let detach = center.addObserver(forName: detachName, object: nil, queue: .main) { [weak self] note in
            guard let self,
                  let deviceID = note.userInfo?["DeviceID"] as? NSNumber else { return }
            let numericID = deviceID.intValue
            for (id, device) in self.usbDevices where device.metadata["deviceID"] == String(numericID) {
                self.usbDevices.removeValue(forKey: id)
            }
            self.emitDevices()
        }

        notificationObservers = [attach, detach]

        // PTUSBHub is Peertalk's usbmuxd client. Starting it emits attach
        // notifications for devices that are already connected.
        _ = PTUSBHub.shared()
    }

    private func startBonjourBrowser() {
        let browser = NWBrowser(
            for: .bonjour(type: SandboxProtocolConstants.bonjourServiceType, domain: nil),
            using: .tcp
        )
        self.browser = browser

        browser.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async {
                switch state {
                case .ready:
                    self?.bonjourStatus = nil
                case .failed(let error):
                    self?.bonjourStatus = "Bonjour unavailable: \(error.localizedDescription)"
                case .waiting(let error):
                    self?.bonjourStatus = "Bonjour waiting: \(error.localizedDescription)"
                case .cancelled:
                    break
                default:
                    break
                }
            }
        }

        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let next = self?.bonjourDevices(from: results) ?? [:]
            DispatchQueue.main.async {
                self?.bonjourDevices = next
                self?.emitDevices()
            }
        }

        browser.start(queue: .main)
    }

    private func bonjourDevices(from results: Set<NWBrowser.Result>) -> [String: SandboxDevice] {
        var devices: [String: SandboxDevice] = [:]
        for result in results {
            guard case .service(let name, let type, let domain, _) = result.endpoint else {
                continue
            }

            let appName = txtValue("appName", metadata: result.metadata)
            let bundleID = txtValue("bundleIdentifier", metadata: result.metadata)
            let id = "bonjour:\(name).\(type).\(domain)"
            let displayName = appName?.isEmpty == false ? appName! : name
            var metadata: [String: String] = [
                "serviceName": name,
                "serviceType": type,
                "domain": domain
            ]
            if let bundleID {
                metadata["bundleIdentifier"] = bundleID
            }

            devices[id] = SandboxDevice(
                id: id,
                name: displayName,
                kind: .webSocket,
                endpoint: .bonjour(
                    BonjourServiceIdentity(name: name, type: type, domain: domain)
                ),
                metadata: metadata
            )
        }
        return devices
    }

    private func txtValue(_ key: String, metadata: NWBrowser.Result.Metadata) -> String? {
        guard case .bonjour(let record) = metadata,
              let entry = record.getEntry(for: key) else {
            return nil
        }
        switch entry {
        case .none, .empty:
            return nil
        case .string(let value):
            return value
        case .data(let data):
            return String(data: data, encoding: .utf8)
        @unknown default:
            return nil
        }
    }

    private func emitDevices() {
        var result: [SandboxDevice] = []

        if includeLoopback {
            result.append(
                SandboxDevice(
                    id: "simulator-loopback",
                    name: "iOS Simulator • WebSocket",
                    kind: .webSocket,
                    endpoint: .tcp(
                        host: "127.0.0.1",
                        port: SandboxProtocolConstants.defaultWebSocketPort
                    ),
                    metadata: ["transport": "loopback-websocket"]
                )
            )
            result.append(
                SandboxDevice(
                    id: "simulator-peertalk",
                    name: "iOS Simulator • Peertalk",
                    kind: .tcp,
                    endpoint: .tcp(
                        host: "127.0.0.1",
                        port: SandboxProtocolConstants.defaultPort
                    ),
                    metadata: ["transport": "loopback-peertalk"]
                )
            )
        }

        result.append(contentsOf: usbDevices.values.sorted { $0.name < $1.name })
        result.append(contentsOf: bonjourDevices.values.sorted { $0.name < $1.name })
        devices = result
    }

    private static func usbStableID(serial: String?, deviceID: Int) -> String {
        if let serial, !serial.isEmpty, serial != "Unknown" {
            return "usbmuxd:\(serial)"
        }
        return "usbmuxd-device:\(deviceID)"
    }
}
