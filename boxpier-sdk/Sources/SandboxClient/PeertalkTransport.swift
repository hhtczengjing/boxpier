import Foundation
import Darwin
import Peertalk
import SandboxProtocol

public final class PeertalkTransport: NSObject, SandboxTransport, @unchecked Sendable {
    public var onDisconnected: ((Error?) -> Void)?

    private let coordinator: RequestCoordinator
    private var channel: PTChannel?
    private var isConnected = false
    private var intentionalClose = false

    public override init() {
        coordinator = RequestCoordinator(label: "com.boxpier.peertalk")
        super.init()
    }

    public func connect(to endpoint: SandboxEndpoint) async throws {
        let port: UInt16
        switch endpoint {
        case .usbmuxd(let deviceID, let endpointPort):
            port = endpointPort
            try await connectUSB(deviceID: deviceID, port: port)
        case .tcp(let host, let endpointPort):
            port = endpointPort
            try await connectTCP(host: host, port: port)
        case .bonjour:
            throw SandboxError(
                code: "unsupported_transport",
                message: "Peertalk transport cannot connect to a Bonjour WebSocket endpoint"
            )
        }
    }

    public func request(
        _ operation: WireOperation,
        body: Data,
        metadata: [String: String]?,
        timeout: TimeInterval
    ) async throws -> WireFrame {
        try await coordinator.request(operation, body: body, metadata: metadata, timeout: timeout) { [weak self] payload, requestID, completion in
            guard let self, let channel = self.channel, self.isConnected else {
                completion(SandboxError(code: "not_connected", message: "Not connected to a device"))
                return
            }
            channel.sendFrame(
                type: SandboxProtocolConstants.peerTalkFrameType,
                tag: requestID,
                payload: payload,
                callback: completion
            )
        }
    }

    public func disconnect() {
        coordinator.queue.async { [weak self] in
            guard let self else { return }
            self.intentionalClose = true
            self.isConnected = false
            let channel = self.channel
            self.channel = nil
            channel?.close()
            self.coordinator.failAll(
                with: SandboxError(code: "disconnected", message: "The connection was closed")
            )
        }
    }

    private func connectUSB(deviceID: Int, port: UInt16) async throws {
        try await openChannel { channel, completion in
            channel.connect(
                to: Int32(port),
                over: PTUSBHub.shared(),
                deviceID: NSNumber(value: deviceID),
                callback: completion
            )
        }
    }

    private func connectTCP(host: String, port: UInt16) async throws {
        try await openChannel { channel, completion in
            let networkOrder = inet_addr(host)
            guard networkOrder != INADDR_NONE else {
                completion(SandboxError(code: "invalid_host", message: "Only numeric IPv4 hosts are supported"))
                return
            }
            let hostOrder = UInt32(bigEndian: networkOrder)
            channel.connect(
                to: port,
                IPv4Address: hostOrder
            ) { error, _ in
                completion(error)
            }
        }
    }

    private func openChannel(
        connect: @escaping (PTChannel, @escaping (Error?) -> Void) -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            coordinator.queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: SandboxError(code: "disconnected", message: "Transport was deallocated"))
                    return
                }

                let previousChannel = self.channel
                self.channel = nil
                previousChannel?.close()
                self.coordinator.failAll(
                    with: SandboxError(code: "disconnected", message: "Previous connection was replaced")
                )

                self.intentionalClose = false
                self.isConnected = false

                let protocolObject = PTProtocol(dispatchQueue: self.coordinator.queue)
                let channel = PTChannel(protocol: protocolObject, delegate: self)
                self.channel = channel

                let completion: (Error?) -> Void = { [weak self] error in
                    guard let self else {
                        continuation.resume(throwing: SandboxError(code: "disconnected", message: "Transport was deallocated"))
                        return
                    }
                    self.coordinator.queue.async {
                        if let error {
                            if self.channel === channel {
                                self.channel = nil
                            }
                            continuation.resume(throwing: error)
                        } else {
                            self.isConnected = true
                            continuation.resume()
                        }
                    }
                }

                connect(channel, completion)
            }
        }
    }
}

extension PeertalkTransport: PTChannelDelegate {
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
        return payloadSize <= maxPayload
    }

    public func channel(
        _ channel: PTChannel,
        didRecieveFrame type: UInt32,
        tag: UInt32,
        payload: Data?
    ) {
        guard type == SandboxProtocolConstants.peerTalkFrameType, let payload else { return }
        coordinator.receive(payload: payload)
    }

    public func channelDidEnd(_ channel: PTChannel, error: Error?) {
        let wasConnected = isConnected
        if self.channel === channel {
            self.channel = nil
        }
        isConnected = false
        coordinator.failAll(
            with: error ?? SandboxError(code: "disconnected", message: "The device disconnected")
        )

        if wasConnected && !intentionalClose {
            DispatchQueue.main.async { [weak self] in
                self?.onDisconnected?(error)
            }
        }
    }
}
