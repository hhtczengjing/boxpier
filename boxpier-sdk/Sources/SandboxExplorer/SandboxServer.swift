import Foundation
import Darwin
import os.log
import Peertalk
import SandboxProtocol

public final class SandboxServer: NSObject {
    public struct Configuration {
        public let port: UInt16
        public let webSocketPort: UInt16?
        public let bonjourEnabled: Bool
        public let bonjourServiceName: String?
        public let token: String
        public let permissions: SandboxPermissions
        public let fileSystem: SandboxFileSystem

        public init(
            port: UInt16 = SandboxProtocolConstants.defaultPort,
            webSocketPort: UInt16? = SandboxProtocolConstants.defaultWebSocketPort,
            bonjourEnabled: Bool = true,
            bonjourServiceName: String? = nil,
            token: String,
            permissions: SandboxPermissions = .readOnly,
            fileSystem: SandboxFileSystem = SandboxFileSystem()
        ) {
            self.port = port
            self.webSocketPort = webSocketPort
            self.bonjourEnabled = bonjourEnabled
            self.bonjourServiceName = bonjourServiceName
            self.token = token
            self.permissions = permissions
            self.fileSystem = fileSystem
        }
    }

    private let configuration: Configuration
    private let broker: SandboxRequestBroker
    private let queue = DispatchQueue(label: "com.boxpier.server", qos: .userInitiated)
    private let logger = OSLog(subsystem: "com.boxpier.sdk", category: "server")
    private var serverChannel: PTChannel?
    private var peers: [ObjectIdentifier: SandboxServerSession] = [:]
    private var isStarting = false
    private var webSocketServer: WebSocketServer?

    public init(configuration: Configuration) {
        self.configuration = configuration
        self.broker = SandboxRequestBroker(
            token: configuration.token,
            permissions: configuration.permissions,
            fileSystem: configuration.fileSystem
        )
        super.init()
    }

    public func start(completion: @escaping (Error?) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.serverChannel == nil, !self.isStarting else {
                completion(nil)
                return
            }
            self.isStarting = true

            let prototype = PTProtocol(dispatchQueue: self.queue)
            let channel = PTChannel(protocol: prototype, delegate: self)
            self.serverChannel = channel

            channel.listen(on: self.configuration.port, IPv4Address: in_addr_t(INADDR_LOOPBACK)) { [weak self] error in
                guard let self else { return }
                self.isStarting = false
                if let error {
                    self.serverChannel = nil
                    os_log("Sandbox server listen failed: %{public}@", log: self.logger, type: .error, String(describing: error))
                } else {
                    os_log("Sandbox Peertalk server listening on 127.0.0.1:%u", log: self.logger, type: .info, self.configuration.port)
                }
                DispatchQueue.main.async {
                    completion(error)
                }
            }
        }
    }

    public func startWebSocket(completion: @escaping (Error?) -> Void) {
        guard let port = configuration.webSocketPort else {
            completion(nil)
            return
        }

        queue.async { [weak self] in
            guard let self else { return }
            if self.webSocketServer == nil {
                self.webSocketServer = WebSocketServer(
                    port: port,
                    bonjourEnabled: self.configuration.bonjourEnabled,
                    bonjourServiceName: self.configuration.bonjourServiceName,
                    processFrame: { [weak self] payload, session, respond, close in
                        self?.process(
                            payload: payload,
                            session: session,
                            respond: respond,
                            close: close
                        )
                    }
                )
            }
            self.webSocketServer?.start(completion: completion)
        }
    }

    public func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.serverChannel?.close()
            self.serverChannel = nil
            self.peers.removeAll()
            self.webSocketServer?.stop()
            self.webSocketServer = nil
        }
    }

    func process(
        payload: Data,
        session: SandboxServerSession,
        respond: @escaping (Data) -> Void,
        close: @escaping () -> Void
    ) {
        do {
            let frame = try WireCodec.decode(payload)
            let result = try broker.handle(message: frame, session: session)
            let responseHeader = WireHeader(
                requestID: frame.header.requestID,
                operation: frame.header.operation,
                kind: .response,
                metadata: result.metadata
            )
            let responseData = try WireCodec.encode(header: responseHeader, body: result.body)
            respond(responseData)
        } catch {
            let sandboxError = error as? SandboxError ?? SandboxError(
                code: "io_error",
                message: "The request could not be completed"
            )
            let decodedHeader = try? WireCodec.decode(payload).header
            let responseHeader = WireHeader(
                requestID: decodedHeader?.requestID ?? 0,
                operation: decodedHeader?.operation ?? "",
                kind: .response,
                error: WireErrorPayload(code: sandboxError.code, message: sandboxError.message)
            )
            if let responseData = try? WireCodec.encode(header: responseHeader) {
                respond(responseData)
            }

            if sandboxError.code == "unauthorized", session.failedAuthenticationAttempts >= 5 {
                close()
            }
        }
    }
}

extension SandboxServer: PTChannelDelegate {
    public func channel(
        _ channel: PTChannel,
        shouldAcceptFrame type: UInt32,
        tag: UInt32,
        payloadSize: UInt32
    ) -> Bool {
        if type == PTFrameTypeEndOfStream {
            return true
        }
        guard type == SandboxProtocolConstants.peerTalkFrameType else {
            return false
        }
        let maxPayload = SandboxProtocolConstants.maxHeaderLength
            + SandboxProtocolConstants.maxChunkSize
            + 64 * 1_024
        guard payloadSize <= maxPayload else {
            os_log("Rejecting oversized frame: %u", log: logger, type: .error, payloadSize)
            channel.close()
            return false
        }
        return true
    }

    public func channel(
        _ channel: PTChannel,
        didRecieveFrame type: UInt32,
        tag: UInt32,
        payload: Data?
    ) {
        guard type == SandboxProtocolConstants.peerTalkFrameType else { return }
        let identifier = ObjectIdentifier(channel)
        let session: SandboxServerSession
        if let existing = peers[identifier] {
            session = existing
        } else {
            session = SandboxServerSession()
            peers[identifier] = session
        }

        process(
            payload: payload ?? Data(),
            session: session,
            respond: { data in
                channel.sendFrame(
                    type: SandboxProtocolConstants.peerTalkFrameType,
                    tag: tag,
                    payload: data,
                    callback: nil
                )
            },
            close: {
                channel.close()
            }
        )
    }

    public func channel(
        _ channel: PTChannel,
        didAcceptConnection otherChannel: PTChannel,
        from address: PTAddress
    ) {
        guard peers.count < 8 else {
            otherChannel.close()
            return
        }
        otherChannel.delegate = self
        peers[ObjectIdentifier(otherChannel)] = SandboxServerSession()
        os_log("Accepted Peertalk connection from %{public}@", log: logger, type: .info, address.name)
    }

    public func channelDidEnd(_ channel: PTChannel, error: Error?) {
        peers.removeValue(forKey: ObjectIdentifier(channel))
        if let error {
            os_log("Channel ended with error: %{public}@", log: logger, type: .error, String(describing: error))
        }
    }
}
