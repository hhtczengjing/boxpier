import Foundation
import SandboxProtocol

public protocol SandboxTransport: AnyObject {
    var onDisconnected: ((Error?) -> Void)? { get set }

    func connect(to endpoint: SandboxEndpoint) async throws
    func request(
        _ operation: WireOperation,
        body: Data,
        metadata: [String: String]?,
        timeout: TimeInterval
    ) async throws -> WireFrame
    func disconnect()
}

public extension SandboxTransport {
    func request(
        _ operation: WireOperation,
        body: Data = Data(),
        metadata: [String: String]? = nil
    ) async throws -> WireFrame {
        try await request(operation, body: body, metadata: metadata, timeout: 30)
    }

    func ping() async throws {
        _ = try await request(.ping, body: Data(), metadata: nil, timeout: 5)
    }
}
