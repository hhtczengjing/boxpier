import XCTest
import SQLite3
@testable import SandboxProtocol
@testable import SandboxExplorer

final class WireCodecTests: XCTestCase {
    func testRoundTripsJSONHeaderAndBinaryBody() throws {
        let header = WireHeader(
            requestID: 42,
            operation: .read,
            kind: .response,
            metadata: ["total-size": "2048"]
        )
        let body = Data([0x00, 0x01, 0xff, 0x10])
        let encoded = try WireCodec.encode(header: header, body: body)
        let decoded = try WireCodec.decode(encoded)

        XCTAssertEqual(decoded.header, header)
        XCTAssertEqual(decoded.body, body)
    }

    func testRejectsTruncatedHeader() throws {
        let frame = try WireCodec.encode(
            header: WireHeader(requestID: 1, operation: .hello, kind: .request)
        )

        XCTAssertThrowsError(try WireCodec.decode(frame.dropLast(2))) { error in
            XCTAssertEqual((error as? SandboxError)?.code, "protocol_error")
        }
    }
}

final class SandboxFileSystemTests: XCTestCase {
    private var temporaryDirectory: URL!
    private var rootDirectory: URL!
    private var fileSystem: SandboxFileSystem!

    override func setUpWithError() throws {
        temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BoxPierKitTests-\(UUID().uuidString)", isDirectory: true)
        rootDirectory = temporaryDirectory.appendingPathComponent("Container", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: rootDirectory.appendingPathComponent("Documents", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Data("hello sandbox".utf8).write(
            to: rootDirectory.appendingPathComponent("Documents/hello.txt")
        )

        let root = SandboxRoot(id: "container", displayName: "Container", url: rootDirectory)
        fileSystem = SandboxFileSystem(roots: [root])
    }

    override func tearDownWithError() throws {
        if let temporaryDirectory {
            try? FileManager.default.removeItem(at: temporaryDirectory)
        }
    }

    func testListsDirectoriesAndReadsFile() throws {
        let rootListing = try fileSystem.list(ListRequest(path: ""))
        XCTAssertEqual(rootListing.entries.map(\.name), ["Documents"])
        XCTAssertTrue(rootListing.entries[0].isDirectory)

        let documents = try fileSystem.list(ListRequest(path: "Documents"))
        XCTAssertEqual(documents.entries.map(\.name), ["hello.txt"])
        XCTAssertEqual(documents.entries[0].path, "Documents/hello.txt")

        let result = try fileSystem.read(ReadRequest(path: "Documents/hello.txt"))
        XCTAssertEqual(String(data: result.data, encoding: .utf8), "hello sandbox")
        XCTAssertEqual(result.totalSize, 13)
        XCTAssertTrue(result.isEOF)
    }

    func testRejectsParentAndAbsolutePaths() {
        assertPathError("../../etc/passwd", expectedCode: "path_escape")
        assertPathError("/etc/passwd", expectedCode: "invalid_path")
    }

    func testRejectsSymlinkEscapingRoot() throws {
        let outside = temporaryDirectory.appendingPathComponent("outside.txt")
        try Data("secret".utf8).write(to: outside)
        let link = rootDirectory.appendingPathComponent("escape.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

        let request = ReadRequest(path: "escape.txt")
        XCTAssertThrowsError(try fileSystem.read(request)) { error in
            XCTAssertEqual((error as? SandboxError)?.code, "path_escape")
        }
    }

    func testCreatesReleasesConsistentSQLiteSnapshot() throws {
        let databaseURL = rootDirectory.appendingPathComponent("Documents/test.sqlite")
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(databaseURL.path, &database), SQLITE_OK)
        let sql = "CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT); INSERT INTO items(name) VALUES ('snapshot');"
        var errorMessage: UnsafeMutablePointer<CChar>?
        XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, &errorMessage), SQLITE_OK)
        sqlite3_free(errorMessage)
        sqlite3_close(database)

        let snapshot = try fileSystem.databaseSnapshot(
            DatabaseSnapshotRequest(path: "Documents/test.sqlite")
        )
        XCTAssertGreaterThan(snapshot.size, 0)
        let data = try fileSystem.read(
            ReadRequest(path: snapshot.snapshotPath, length: SandboxProtocolConstants.maxChunkSize)
        )
        XCTAssertEqual(String(data: data.data.prefix(15), encoding: .ascii), "SQLite format 3")

        try fileSystem.releaseSnapshot(
            DatabaseReleaseRequest(snapshotPath: snapshot.snapshotPath)
        )
    }

    private func assertPathError(_ path: String, expectedCode: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try fileSystem.list(ListRequest(path: path))) { error in
            XCTAssertEqual((error as? SandboxError)?.code, expectedCode, file: file, line: line)
        }
    }
}
