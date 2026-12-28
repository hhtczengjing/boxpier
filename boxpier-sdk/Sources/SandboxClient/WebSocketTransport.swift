import Foundation
import SandboxProtocol

private final class BonjourResolver: NSObject, NetServiceDelegate {
    private var continuation: CheckedContinuation<(host: String, port: UInt16), Error>?
    private var service: NetService?

    func resolve(_ identity: BonjourServiceIdentity) async throws -> (host: String, port: UInt16) {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let service = NetService(
                domain: identity.domain,
                type: identity.type,
                name: identity.name
            )
            self.service = service
            service.delegate = self
            service.resolve(withTimeout: 8)
        }
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard let host = sender.hostName, sender.port > 0, sender.port <= Int(UInt16.max) else {
            fail(SandboxError(code: "bonjour_resolve", message: "Bonjour service has no usable address"))
            return
        }
        continuation?.resume(returning: (host, UInt16(sender.port)))
        continuation = nil
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        fail(SandboxError(code: "bonjour_resolve", message: "Unable to resolve the Bonjour service"))
    }

    private func fail(_ error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}

public final class WebSocketTransport: NSObject, SandboxTransport, @unchecked Sendable {
    public var onDisconnected: ((Error?) -> Void)?

    private let coordinator: RequestCoordinator
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var bonjourResolver: BonjourResolver?
    private var isConnected = false
    private var intentionalClose = false
    private var connectContinuation: CheckedContinuation<Void, Error>?
    private var connectTimeoutWorkItem: DispatchWorkItem?

    public override init() {
        coordinator = RequestCoordinator(label: "com.boxpier.websocket")
        super.init()
    }

    public func connect(to endpoint: SandboxEndpoint) async throws {
        let host: String
        let port: UInt16

        switch endpoint {
        case .bonjour(let service):
            let resolver = BonjourResolver()
            bonjourResolver = resolver
            let resolved = try await resolver.resolve(service)
            bonjourResolver = nil
            host = resolved.host
            port = resolved.port
        case .tcp(let directHost, let directPort):
            host = directHost
            port = directPort
        case .usbmuxd:
            throw SandboxError(
                code: "unsupported_transport",
                message: "WebSocket transport cannot connect to a usbmuxd endpoint"
            )
        }

        try await open(host: host, port: port)
    }

    public func request(
        _ operation: WireOperation,
        body: Data,
        metadata: [String: String]?,
        timeout: TimeInterval
    ) async throws -> WireFrame {
        try await coordinator.request(operation, body: body, metadata: metadata, timeout: timeout) { [weak self] payload, _, completion in
            guard let self, let task = self.task, self.isConnected else {
                completion(SandboxError(code: "not_connected", message: "WebSocket is not connected"))
                return
            }
            task.send(.data(payload)) { error in
                completion(error)
            }
        }
    }

    public func disconnect() {
        coordinator.queue.async { [weak self] in
            guard let self else { return }
            self.intentionalClose = true
            self.isConnected = false
            self.connectTimeoutWorkItem?.cancel()
            self.connectTimeoutWorkItem = nil
            let task = self.task
            let session = self.session
            self.task = nil
            self.session = nil
            task?.cancel(with: .goingAway, reason: nil)
            session?.invalidateAndCancel()
            self.coordinator.failAll(
                with: SandboxError(code: "disconnected", message: "The WebSocket was closed")
            )
        }
    }

    private func open(host: String, port: UInt16) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            coordinator.queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: SandboxError(code: "disconnected", message: "Transport was deallocated"))
                    return
                }

                self.task?.cancel(with: .goingAway, reason: nil)
                self.session?.invalidateAndCancel()
                self.coordinator.failAll(
                    with: SandboxError(code: "disconnected", message: "Previous connection was replaced")
                )

                self.intentionalClose = false
                self.isConnected = false
                self.connectContinuation = continuation

                let configuration = URLSessionConfiguration.default
                configuration.waitsForConnectivity = true
                configuration.timeoutIntervalForRequest = 15
                let operationQueue = OperationQueue()
                operationQueue.maxConcurrentOperationCount = 1
                let session = URLSession(
                    configuration: configuration,
                    delegate: self,
                    delegateQueue: operationQueue
                )
                self.session = session

                let escapedHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
                guard let url = URL(string: "ws://\(escapedHost):\(port)/") else {
                    self.finishConnect(
                        with: SandboxError(code: "invalid_url", message: "Invalid WebSocket URL")
                    )
                    return
                }

                let task = session.webSocketTask(with: url)
                task.maximumMessageSize = 4 * 1024 * 1024
                self.task = task
                task.resume()

                let timeout = DispatchWorkItem { [weak self] in
                    guard let self, self.connectContinuation != nil else { return }
                    self.finishConnect(
                        with: SandboxError(code: "connect_timeout", message: "WebSocket connection timed out")
                    )
                    self.task?.cancel(with: .goingAway, reason: nil)
                }
                self.connectTimeoutWorkItem = timeout
                self.coordinator.queue.asyncAfter(deadline: .now() + 10, execute: timeout)
            }
        }
    }

    private func finishConnect(with error: Error? = nil) {
        connectTimeoutWorkItem?.cancel()
        connectTimeoutWorkItem = nil
        guard let continuation = connectContinuation else { return }
        connectContinuation = nil
        if let error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume()
        }
    }

    private func receiveLoop() {
        guard let task else { return }
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                switch message {
                case .data(let data):
                    self.coordinator.receive(payload: data)
                case .string(let text):
                    if let data = text.data(using: .utf8) {
                        self.coordinator.receive(payload: data)
                    }
                @unknown default:
                    break
                }
                if self.isConnected {
                    self.receiveLoop()
                }
            case .failure(let error):
                self.handleEnd(error: error)
            }
        }
    }

    private func handleEnd(error: Error?) {
        let wasConnected = isConnected
        isConnected = false
        task = nil
        session?.invalidateAndCancel()
        session = nil
        coordinator.failAll(
            with: error ?? SandboxError(code: "disconnected", message: "The WebSocket disconnected")
        )

        if connectContinuation != nil {
            finishConnect(with: error ?? SandboxError(code: "connect_failed", message: "WebSocket connection failed"))
        }

        if wasConnected && !intentionalClose {
            DispatchQueue.main.async { [weak self] in
                self?.onDisconnected?(error)
            }
        }
    }
}

extension WebSocketTransport: URLSessionWebSocketDelegate {
    public func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        coordinator.queue.async { [weak self] in
            guard let self, self.task === webSocketTask else { return }
            self.isConnected = true
            self.finishConnect()
            self.receiveLoop()
        }
    }

    public func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        coordinator.queue.async { [weak self] in
            self?.handleEnd(error: nil)
        }
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        coordinator.queue.async { [weak self] in
            guard let self, self.task === task || self.connectContinuation != nil else { return }
            self.handleEnd(error: error)
        }
    }
}
