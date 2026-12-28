import Foundation
import Combine
import SandboxProtocol

@MainActor
public final class DeviceSession: ObservableObject, Identifiable {
    public nonisolated let deviceID: String

    @Published public var state: SandboxConnectionState = .idle
    @Published public var hello: HelloResponse?
    @Published public var permissions: SandboxPermissions = .readOnly
    @Published public var lastError: String?

    var transport: SandboxTransport?
    var shouldReconnect = false
    var isAutomaticRoute = false
    var reconnectAttempt = 0
    var reconnectTask: Task<Void, Never>?
    var heartbeatTask: Task<Void, Never>?
    var wasDeviceMissing = false

    public init(deviceID: String) {
        self.deviceID = deviceID
    }

    public nonisolated var id: String { deviceID }
}

@MainActor
public final class ConnectionManager: ObservableObject {
    @Published public private(set) var sessions: [String: DeviceSession] = [:]
    @Published public var activeDeviceID: String?
    @Published public private(set) var isRoutingAutomatically = false
    @Published public var lastRouteReport: String?

    public let registry: DeviceRegistry
    public var pairingToken: String
    public var clientName = "BoxPier Mac"
    public var clientVersion = "0.4.0"
    public var reconnectPolicy: ReconnectPolicy
    public var transportFactory: ((SandboxDevice) -> SandboxTransport)?

    private var cancellables = Set<AnyCancellable>()

    public init(
        registry: DeviceRegistry = DeviceRegistry(),
        pairingToken: String = "debug-token",
        reconnectPolicy: ReconnectPolicy = ReconnectPolicy()
    ) {
        self.registry = registry
        self.pairingToken = pairingToken
        self.reconnectPolicy = reconnectPolicy
        observeDeviceUpdates()
    }

    public var activeSession: DeviceSession? {
        guard let activeDeviceID else { return nil }
        return sessions[activeDeviceID]
    }

    public func session(for deviceID: String) -> DeviceSession {
        if let session = sessions[deviceID] {
            return session
        }
        let session = DeviceSession(deviceID: deviceID)
        sessions[deviceID] = session
        return session
    }

    public func activate(deviceID: String) {
        activeDeviceID = deviceID
        _ = session(for: deviceID)
    }

    @discardableResult
    public func connectPreferred() async -> Bool {
        await connectAutomatically()
    }

    /// Attempts routes in priority order. A route is considered usable only
    /// after transport connection, hello and authentication all succeed.
    @discardableResult
    public func connectAutomatically(candidates: [SandboxDevice]? = nil) async -> Bool {
        guard !isRoutingAutomatically else { return false }
        isRoutingAutomatically = true
        lastRouteReport = nil
        defer { isRoutingAutomatically = false }

        let routes = candidates ?? DeviceSelectionPolicy.rankedDevices(in: registry.devices)
        guard !routes.isEmpty else {
            lastRouteReport = "未发现可连接的 USB、Bonjour 或模拟器通道。"
            return false
        }

        var errors: [String] = []

        for device in routes {
            let session = session(for: device.id)
            activeDeviceID = device.id

            if session.state.isConnected {
                session.shouldReconnect = true
                session.isAutomaticRoute = true
                return true
            }
            if session.state.isBusy {
                continue
            }

            session.shouldReconnect = false
            session.isAutomaticRoute = false
            session.reconnectAttempt = 0
            session.wasDeviceMissing = false

            do {
                try await establish(session: session, device: device)
                session.shouldReconnect = true
                session.isAutomaticRoute = true
                return true
            } catch {
                let message = error.localizedDescription
                errors.append("\(device.name): \(message)")
                session.lastError = message
                session.state = .failed(message)
            }
        }

        let summary = "所有 \(routes.count) 个候选通道均无法连接。"
        let report = ([summary] + errors).joined(separator: "\n")
        lastRouteReport = report

        if let lastDevice = routes.last {
            let session = session(for: lastDevice.id)
            session.shouldReconnect = false
            session.isAutomaticRoute = false
            session.lastError = report
            session.state = .failed(summary)
        }
        return false
    }

    public func connect(deviceID: String) async {
        guard let device = registry.device(id: deviceID) else { return }
        await connect(device: device)
    }

    public func connect(device: SandboxDevice) async {
        let session = session(for: device.id)
        activeDeviceID = device.id
        lastRouteReport = nil

        if session.state.isConnected || session.state.isBusy {
            return
        }

        session.shouldReconnect = true
        session.isAutomaticRoute = false
        session.reconnectAttempt = 0
        session.wasDeviceMissing = false

        do {
            try await establish(session: session, device: device)
        } catch {
            handleManualFailure(session: session, error: error)
        }
    }

    public func reconnect(deviceID: String) async {
        let session = session(for: deviceID)
        session.shouldReconnect = true
        session.isAutomaticRoute = false
        session.reconnectAttempt = 0
        session.wasDeviceMissing = false
        guard let device = registry.device(id: deviceID) else {
            session.state = .waitingForDevice
            return
        }
        do {
            try await establish(session: session, device: device)
        } catch {
            handleManualFailure(session: session, error: error)
        }
    }

    public func disconnect(deviceID: String) {
        guard let session = sessions[deviceID] else { return }
        session.shouldReconnect = false
        session.isAutomaticRoute = false
        session.reconnectAttempt = 0
        session.reconnectTask?.cancel()
        session.reconnectTask = nil
        session.heartbeatTask?.cancel()
        session.heartbeatTask = nil
        session.transport?.disconnect()
        session.transport = nil
        session.hello = nil
        session.state = .disconnected
        session.lastError = nil
        lastRouteReport = nil
    }

    public func disconnectAll() {
        for deviceID in sessions.keys {
            disconnect(deviceID: deviceID)
        }
    }

    public func request(
        deviceID: String? = nil,
        operation: WireOperation,
        body: Data = Data(),
        metadata: [String: String]? = nil,
        timeout: TimeInterval = 30
    ) async throws -> WireFrame {
        let id = deviceID ?? activeDeviceID
        guard let id,
              let session = sessions[id],
              session.state.isConnected,
              let transport = session.transport else {
            throw SandboxError(code: "not_connected", message: "No connected device session")
        }
        return try await transport.request(
            operation,
            body: body,
            metadata: metadata,
            timeout: timeout
        )
    }

    private func establish(session: DeviceSession, device: SandboxDevice) async throws {
        session.reconnectTask?.cancel()
        session.reconnectTask = nil
        session.heartbeatTask?.cancel()
        session.heartbeatTask = nil
        session.lastError = nil

        if session.reconnectAttempt > 0 {
            session.state = .reconnecting(attempt: session.reconnectAttempt)
        } else {
            session.state = .connecting
        }

        let transport = makeTransport(for: device)
        session.transport = transport
        transport.onDisconnected = { [weak self, weak session] error in
            guard let session else { return }
            let deviceID = session.deviceID
            Task { @MainActor in
                self?.handleDisconnect(deviceID: deviceID, error: error)
            }
        }

        do {
            try await transport.connect(to: device.endpoint)
            session.state = .authenticating

            let helloRequest = HelloRequest(clientName: clientName, clientVersion: clientVersion)
            let helloFrame = try await transport.request(
                .hello,
                body: try SandboxJSON.encoder.encode(helloRequest)
            )
            let hello = try SandboxJSON.decoder.decode(HelloResponse.self, from: helloFrame.body)

            if hello.requiresAuthentication {
                let authRequest = AuthRequest(
                    token: pairingToken,
                    clientName: clientName,
                    clientVersion: clientVersion
                )
                let authFrame = try await transport.request(
                    .auth,
                    body: try SandboxJSON.encoder.encode(authRequest)
                )
                let auth = try SandboxJSON.decoder.decode(AuthResponse.self, from: authFrame.body)
                session.permissions = auth.permissions
            } else {
                session.permissions = SandboxPermissions(
                    canRead: true,
                    canWrite: false,
                    canRestore: false
                )
            }

            session.hello = hello
            session.state = .connected
            session.reconnectAttempt = 0
            session.wasDeviceMissing = false
            session.lastError = nil
            startHeartbeat(for: session)
        } catch {
            transport.disconnect()
            if session.transport === transport {
                session.transport = nil
            }
            throw error
        }
    }

    private func makeTransport(for device: SandboxDevice) -> SandboxTransport {
        if let transportFactory {
            return transportFactory(device)
        }
        switch device.kind {
        case .webSocket:
            return WebSocketTransport()
        case .usbmuxd, .tcp:
            return PeertalkTransport()
        }
    }

    private func handleManualFailure(session: DeviceSession, error: Error) {
        if let sandboxError = error as? SandboxError,
           sandboxError.code == "unauthorized" {
            session.shouldReconnect = false
            session.lastError = sandboxError.message
            session.state = .failed(sandboxError.message)
            return
        }
        handleDisconnect(deviceID: session.deviceID, error: error)
    }

    private func handleDisconnect(deviceID: String, error: Error?) {
        guard let session = sessions[deviceID] else { return }
        session.heartbeatTask?.cancel()
        session.heartbeatTask = nil
        session.transport = nil

        guard session.shouldReconnect else {
            session.state = .disconnected
            return
        }

        session.lastError = error?.localizedDescription

        if session.isAutomaticRoute {
            session.isAutomaticRoute = false
            scheduleAutomaticRecovery(session: session)
            return
        }

        let deviceExists = registry.devices.contains { $0.id == deviceID }
        if !deviceExists {
            session.wasDeviceMissing = true
            session.reconnectTask?.cancel()
            session.reconnectTask = nil
            session.state = .waitingForDevice
            return
        }

        scheduleReconnect(session: session)
    }

    private func scheduleAutomaticRecovery(session: DeviceSession) {
        session.reconnectTask?.cancel()
        session.reconnectAttempt += 1
        guard session.reconnectAttempt <= reconnectPolicy.maximumAttempts else {
            session.shouldReconnect = false
            session.state = .failed(session.lastError ?? "Automatic recovery attempts exhausted")
            return
        }

        let attempt = session.reconnectAttempt
        let delay = reconnectPolicy.delay(for: attempt)
        session.shouldReconnect = false
        session.state = .reconnecting(attempt: attempt)

        session.reconnectTask = Task { [weak self] in
            let nanoseconds = UInt64(delay * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled, let self else { return }
            session.reconnectTask = nil
            _ = await self.connectAutomatically()
        }
    }

    private func scheduleReconnect(session: DeviceSession) {
        session.reconnectTask?.cancel()
        guard session.shouldReconnect else { return }

        session.reconnectAttempt += 1
        guard session.reconnectAttempt <= reconnectPolicy.maximumAttempts else {
            session.shouldReconnect = false
            session.state = .failed(session.lastError ?? "Reconnection attempts exhausted")
            return
        }

        let attempt = session.reconnectAttempt
        let delay = reconnectPolicy.delay(for: attempt)
        session.state = .reconnecting(attempt: attempt)
        let deviceID = session.deviceID

        session.reconnectTask = Task { [weak self] in
            let nanoseconds = UInt64(delay * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled,
                  let self,
                  let session = self.sessions[deviceID],
                  session.shouldReconnect,
                  let device = self.registry.device(id: deviceID) else {
                return
            }
            do {
                try await self.establish(session: session, device: device)
            } catch {
                self.handleDisconnect(deviceID: deviceID, error: error)
            }
        }
    }

    private func startHeartbeat(for session: DeviceSession) {
        session.heartbeatTask?.cancel()
        session.heartbeatTask = Task { [weak self, weak session] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard !Task.isCancelled,
                      let self,
                      let session,
                      session.state.isConnected,
                      let transport = session.transport else {
                    return
                }

                do {
                    try await transport.ping()
                } catch {
                    transport.disconnect()
                    self.handleDisconnect(deviceID: session.deviceID, error: error)
                    return
                }
            }
        }
    }

    private func observeDeviceUpdates() {
        registry.$devices
            .receive(on: RunLoop.main)
            .sink { [weak self] devices in
                guard let self else { return }
                for session in self.sessions.values where session.shouldReconnect {
                    let exists = devices.contains { $0.id == session.deviceID }
                    if !exists {
                        session.wasDeviceMissing = true
                        session.reconnectTask?.cancel()
                        session.reconnectTask = nil
                        if !session.state.isBusy {
                            session.state = .waitingForDevice
                        }
                    } else if session.wasDeviceMissing {
                        session.wasDeviceMissing = false
                        session.reconnectAttempt = 0
                        guard let device = self.registry.device(id: session.deviceID) else { continue }
                        Task { @MainActor in
                            do {
                                try await self.establish(session: session, device: device)
                            } catch {
                                self.handleDisconnect(deviceID: session.deviceID, error: error)
                            }
                        }
                    }
                }
            }
            .store(in: &cancellables)
    }
}
