import Foundation
import UIKit
import SandboxExplorer

@MainActor
final class SampleServerModel: ObservableObject {
    @Published private(set) var status = "Preparing sample files…"
    @Published private(set) var webSocketStatus = "Starting…"
    @Published private(set) var isListening = false
    @Published private(set) var isWebSocketListening = false
    @Published private(set) var sampleDataError: String?

    let port: UInt16 = SandboxProtocolConstants.defaultPort
    let webSocketPort: UInt16 = SandboxProtocolConstants.defaultWebSocketPort
    let token: String

    private var server: SandboxServer?
    private var hasStarted = false

    init() {
        token = ProcessInfo.processInfo.environment["SDE_PAIRING_TOKEN"] ?? "debug-token"
    }

    func startIfNeeded() {
        guard !hasStarted else { return }
        hasStarted = true

        do {
            try SampleDataFactory.populateIfNeeded()
        } catch {
            sampleDataError = error.localizedDescription
        }

        let serviceName = "\(UIDevice.current.name) · Sandbox"
        let configuration = SandboxServer.Configuration(
            port: port,
            webSocketPort: webSocketPort,
            bonjourServiceName: serviceName,
            token: token,
            permissions: .fullAccess
        )
        let server = SandboxServer(configuration: configuration)
        self.server = server
        status = "Starting Peertalk…"
        webSocketStatus = "Starting WebSocket…"

        server.start { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    self.isListening = false
                    self.status = "Failed: \(error.localizedDescription)"
                } else {
                    self.isListening = true
                    self.status = "USB / Peertalk on \(self.port)"
                }
            }
        }

        server.startWebSocket { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    self.isWebSocketListening = false
                    self.webSocketStatus = "Unavailable: \(error.localizedDescription)"
                } else {
                    self.isWebSocketListening = true
                    self.webSocketStatus = "WebSocket + Bonjour on \(self.webSocketPort)"
                }
            }
        }
    }

    func restart() {
        server?.stop()
        server = nil
        hasStarted = false
        isListening = false
        isWebSocketListening = false
        startIfNeeded()
    }
}
