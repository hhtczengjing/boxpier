import Foundation

public enum SandboxProtocolConstants {
    public static let version: UInt32 = 1
    public static let defaultPort: UInt16 = 47823
    public static let defaultWebSocketPort: UInt16 = 47824
    public static let bonjourServiceType = "_boxpier._tcp"
    public static let peerTalkFrameType: UInt32 = 47_823
    public static let maxHeaderLength = 1_024 * 1_024
    public static let maxChunkSize = 256 * 1_024
    public static let defaultListLimit = 200
    public static let maxListLimit = 500
}

public enum WireKind: String, Codable, Sendable {
    case request
    case response
}

public enum WireOperation: String, Codable, Sendable {
    case hello
    case auth
    case list
    case read
    case ping
    case createDirectory
    case uploadBegin
    case uploadChunk
    case uploadCommit
    case uploadCancel
    case databaseSnapshot
    case databaseRelease
    case restoreArchive
}

public struct WireErrorPayload: Codable, Equatable, Sendable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

public struct WireHeader: Codable, Equatable {
    public let protocolVersion: UInt32
    public let requestID: UInt32
    public let operation: String
    public let kind: WireKind
    public let error: WireErrorPayload?
    public let metadata: [String: String]?

    public init(
        protocolVersion: UInt32 = SandboxProtocolConstants.version,
        requestID: UInt32,
        operation: String,
        kind: WireKind,
        error: WireErrorPayload? = nil,
        metadata: [String: String]? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.requestID = requestID
        self.operation = operation
        self.kind = kind
        self.error = error
        self.metadata = metadata
    }

    public init(
        protocolVersion: UInt32 = SandboxProtocolConstants.version,
        requestID: UInt32,
        operation: WireOperation,
        kind: WireKind,
        error: WireErrorPayload? = nil,
        metadata: [String: String]? = nil
    ) {
        self.init(
            protocolVersion: protocolVersion,
            requestID: requestID,
            operation: operation.rawValue,
            kind: kind,
            error: error,
            metadata: metadata
        )
    }
}

public struct WireFrame: Equatable {
    public let header: WireHeader
    public let body: Data

    public init(header: WireHeader, body: Data = Data()) {
        self.header = header
        self.body = body
    }
}

public enum WireCodec {
    public static func encode(header: WireHeader, body: Data = Data()) throws -> Data {
        let headerData = try SandboxJSON.encoder.encode(header)
        guard headerData.count <= SandboxProtocolConstants.maxHeaderLength else {
            throw SandboxError.protocolError("Header is too large")
        }

        var result = Data()
        var headerLength = UInt32(headerData.count).bigEndian
        withUnsafeBytes(of: &headerLength) { bytes in
            result.append(contentsOf: bytes)
        }
        result.append(headerData)
        result.append(body)
        return result
    }

    public static func decode(_ data: Data) throws -> WireFrame {
        guard data.count >= 4 else {
            throw SandboxError.protocolError("Frame is shorter than its header length")
        }

        let headerLength = data.prefix(4).withUnsafeBytes { bytes -> UInt32 in
            bytes.loadUnaligned(as: UInt32.self).bigEndian
        }

        guard headerLength <= SandboxProtocolConstants.maxHeaderLength else {
            throw SandboxError.protocolError("Frame header exceeds the configured limit")
        }

        let headerStart = data.startIndex + 4
        let headerEnd = headerStart + Int(headerLength)
        guard headerEnd <= data.endIndex else {
            throw SandboxError.protocolError("Frame payload is truncated")
        }

        let headerData = data[headerStart..<headerEnd]
        let header = try SandboxJSON.decoder.decode(WireHeader.self, from: headerData)
        let body = data[headerEnd..<data.endIndex]
        return WireFrame(header: header, body: Data(body))
    }
}

public enum SandboxJSON {
    public static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    public static let decoder = JSONDecoder()
}

public struct SandboxError: Error, LocalizedError, Equatable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }

    public static func protocolError(_ message: String) -> SandboxError {
        SandboxError(code: "protocol_error", message: message)
    }

    public var errorDescription: String? {
        message
    }
}
