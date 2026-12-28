import Foundation
import SandboxProtocol

final class RequestCoordinator: @unchecked Sendable {
    private struct PendingRequest {
        let continuation: CheckedContinuation<WireFrame, Error>
        var timeoutWorkItem: DispatchWorkItem?
    }

    let queue: DispatchQueue
    private var pendingRequests: [UInt32: PendingRequest] = [:]
    private var nextRequestID: UInt32 = 1

    init(label: String) {
        queue = DispatchQueue(label: label, qos: .userInitiated)
    }

    func request(
        _ operation: WireOperation,
        body: Data,
        metadata: [String: String]? = nil,
        timeout: TimeInterval,
        send: @escaping (Data, UInt32, @escaping (Error?) -> Void) -> Void
    ) async throws -> WireFrame {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: SandboxError(code: "disconnected", message: "Transport was deallocated"))
                    return
                }

                let requestID = self.makeRequestID()
                let header = WireHeader(
                    requestID: requestID,
                    operation: operation,
                    kind: .request,
                    metadata: metadata
                )

                let payload: Data
                do {
                    payload = try WireCodec.encode(header: header, body: body)
                } catch {
                    continuation.resume(throwing: error)
                    return
                }

                let timeoutWorkItem = DispatchWorkItem { [weak self] in
                    self?.failOnQueue(
                        id: requestID,
                        error: SandboxError(code: "timeout", message: "The device did not respond in time")
                    )
                }
                self.pendingRequests[requestID] = PendingRequest(
                    continuation: continuation,
                    timeoutWorkItem: timeoutWorkItem
                )
                self.queue.asyncAfter(deadline: .now() + timeout, execute: timeoutWorkItem)

                send(payload, requestID) { [weak self] error in
                    guard let error else { return }
                    self?.queue.async {
                        self?.failOnQueue(id: requestID, error: error)
                    }
                }
            }
        }
    }

    func receive(payload: Data) {
        queue.async { [weak self] in
            guard let self, let frame = try? WireCodec.decode(payload) else { return }
            guard let pending = self.pendingRequests.removeValue(forKey: frame.header.requestID) else {
                return
            }
            pending.timeoutWorkItem?.cancel()

            if let errorPayload = frame.header.error {
                pending.continuation.resume(
                    throwing: SandboxError(code: errorPayload.code, message: errorPayload.message)
                )
            } else {
                pending.continuation.resume(returning: frame)
            }
        }
    }

    func failAll(with error: Error) {
        queue.async { [weak self] in
            self?.failAllOnQueue(with: error)
        }
    }

    private func failAllOnQueue(with error: Error) {
        let pending = pendingRequests
        pendingRequests.removeAll()
        for request in pending.values {
            request.timeoutWorkItem?.cancel()
            request.continuation.resume(throwing: error)
        }
    }

    private func failOnQueue(id: UInt32, error: Error) {
        guard let request = pendingRequests.removeValue(forKey: id) else { return }
        request.timeoutWorkItem?.cancel()
        request.continuation.resume(throwing: error)
    }

    private func makeRequestID() -> UInt32 {
        let id = nextRequestID
        nextRequestID &+= 1
        if nextRequestID == 0 {
            nextRequestID = 1
        }
        return id
    }
}
