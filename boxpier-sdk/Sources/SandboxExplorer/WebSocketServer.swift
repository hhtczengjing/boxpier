import Foundation
import Network
import os.log
import SandboxProtocol

final class WebSocketServer {
    typealias FrameProcessor = (
        Data,
        SandboxServerSession,
        @escaping (Data) -> Void,
        @escaping () -> Void
    ) -> Void

    private final class Peer {
        let connection: NWConnection
        let session = SandboxServerSession()

        init(connection: NWConnection) {
            self.connection = connection
        }
    }

    private let port: UInt16
    private let bonjourEnabled: Bool
    private let configuredServiceName: String?
    private let processFrame: FrameProcessor
    private let queue = DispatchQueue(label: "com.boxpier.websocket.server", qos: .userInitiated)
    private let logger = OSLog(subsystem: "com.boxpier.sdk", category: "websocket")
    private var listener: NWListener?
    private var peers: [ObjectIdentifier: Peer] = [:]

    init(
        port: UInt16,
        bonjourEnabled: Bool,
        bonjourServiceName: String?,
        processFrame: @escaping FrameProcessor
    ) {
        self.port = port
        self.bonjourEnabled = bonjourEnabled
        self.configuredServiceName = bonjourServiceName
        self.processFrame = processFrame
    }

    func start(completion: @escaping (Error?) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.listener == nil else {
                DispatchQueue.main.async { completion(nil) }
                return
            }

            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            let webSocketOptions = NWProtocolWebSocket.Options()
            webSocketOptions.autoReplyPing = true
            parameters.defaultProtocolStack.applicationProtocols.insert(webSocketOptions, at: 0)

            do {
                let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: self.port)!)
                self.listener = listener
                if self.bonjourEnabled {
                    self.configureBonjour(for: listener)
                }

                var completedStart = false
                let listeningPort = self.port
                listener.stateUpdateHandler = { [weak self] state in
                    switch state {
                    case .ready:
                        os_log("WebSocket server listening on port %u", log: self?.logger ?? .default, type: .info, listeningPort)
                        if !completedStart {
                            completedStart = true
                            DispatchQueue.main.async { completion(nil) }
                        }
                    case .failed(let error):
                        os_log("WebSocket listener failed: %{public}@", log: self?.logger ?? .default, type: .error, String(describing: error))
                        if !completedStart {
                            completedStart = true
                            DispatchQueue.main.async { completion(error) }
                        }
                        self?.listener = nil
                    case .cancelled:
                        if !completedStart {
                            completedStart = true
                            DispatchQueue.main.async {
                                completion(SandboxError(code: "cancelled", message: "WebSocket listener was cancelled"))
                            }
                        }
                    default:
                        break
                    }
                }

                listener.newConnectionHandler = { [weak self] connection in
                    self?.accept(connection)
                }
                listener.start(queue: self.queue)
            } catch {
                DispatchQueue.main.async { completion(error) }
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.listener?.cancel()
            self.listener = nil
            for peer in self.peers.values {
                peer.connection.cancel()
            }
            self.peers.removeAll()
        }
    }

    private func configureBonjour(for listener: NWListener) {
        let bundle = Bundle.main
        let appName = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? "Sandbox App"
        let serviceName = configuredServiceName ?? appName
        let txtRecord = NWTXTRecord([
            "appName": appName,
            "bundleIdentifier": bundle.bundleIdentifier ?? "unknown",
            "protocolVersion": String(SandboxProtocolConstants.version),
            "transport": "websocket"
        ])
        listener.service = NWListener.Service(
            name: serviceName,
            type: SandboxProtocolConstants.bonjourServiceType,
            domain: nil,
            txtRecord: txtRecord
        )
    }

    private func accept(_ connection: NWConnection) {
        let peer = Peer(connection: connection)
        peers[ObjectIdentifier(connection)] = peer

        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.peers.removeValue(forKey: ObjectIdentifier(connection))
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveLoop(peer: peer)
    }

    private func receiveLoop(peer: Peer) {
        peer.connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if error != nil {
                self.peers.removeValue(forKey: ObjectIdentifier(peer.connection))
                peer.connection.cancel()
                return
            }

            if let data {
                let maxPayload = SandboxProtocolConstants.maxHeaderLength
                    + SandboxProtocolConstants.maxChunkSize
                    + 64 * 1_024
                guard data.count <= maxPayload else {
                    peer.connection.cancel()
                    return
                }

                self.processFrame(
                    data,
                    peer.session,
                    { [weak self, weak peer] response in
                        guard let self, let peer else { return }
                        self.send(response, to: peer)
                    },
                    { [weak peer] in
                        peer?.connection.cancel()
                    }
                )
            }

            if self.peers[ObjectIdentifier(peer.connection)] != nil {
                self.receiveLoop(peer: peer)
            }
        }
    }

    private func send(_ data: Data, to peer: Peer) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .binary)
        let context = NWConnection.ContentContext(
            identifier: "sandbox-frame",
            metadata: [metadata]
        )
        peer.connection.send(
            content: data,
            contentContext: context,
            isComplete: true,
            completion: .contentProcessed { [weak self] error in
                if let error, let self {
                    os_log("WebSocket send failed: %{public}@", log: self.logger, type: .error, String(describing: error))
                }
            }
        )
    }
}
