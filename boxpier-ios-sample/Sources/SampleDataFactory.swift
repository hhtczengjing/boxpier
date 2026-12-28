import Foundation
import UIKit
import SQLite3

enum SampleDataFactory {
    static func populateIfNeeded() throws {
        let fileManager = FileManager.default
        let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let nested = documents.appendingPathComponent("Nested", isDirectory: true)
        try fileManager.createDirectory(at: nested, withIntermediateDirectories: true)

        let textURL = documents.appendingPathComponent("welcome.txt")
        if !fileManager.fileExists(atPath: textURL.path) {
            let text = """
            BoxPier sample file.

            This file is served by the embedded SDK over Peertalk.
            You can browse Documents, Library and tmp from the macOS app.
            """
            try Data(text.utf8).write(to: textURL)
        }

        let jsonURL = documents.appendingPathComponent("profile.json")
        if !fileManager.fileExists(atPath: jsonURL.path) {
            let json: [String: Any] = [
                "name": "BoxPier Sample",
                "enabled": true,
                "items": [1, 2, 3],
                "nested": ["key": "value"]
            ]
            let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: jsonURL)
        }

        let plistURL = documents.appendingPathComponent("settings.plist")
        if !fileManager.fileExists(atPath: plistURL.path) {
            let plist: [String: Any] = [
                "apiBaseURL": "https://example.com",
                "featureEnabled": true,
                "retryCount": 3
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: plistURL)
        }

        let imageURL = documents.appendingPathComponent("sample-image.png")
        if !fileManager.fileExists(atPath: imageURL.path), let imageData = makeSampleImage().pngData() {
            try imageData.write(to: imageURL)
        }

        let nestedURL = nested.appendingPathComponent("nested.txt")
        if !fileManager.fileExists(atPath: nestedURL.path) {
            try Data("Nested directory works.\n".utf8).write(to: nestedURL)
        }

        let databaseURL = documents.appendingPathComponent("sample.sqlite")
        if !fileManager.fileExists(atPath: databaseURL.path) {
            try createDatabase(at: databaseURL)
        }
    }

    private static func makeSampleImage() -> UIImage {
        let size = CGSize(width: 720, height: 420)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { context in
            UIColor.systemIndigo.setFill()
            context.fill(CGRect(origin: .zero, size: size))

            let colors: [UIColor] = [.systemPink, .systemOrange, .systemYellow, .systemGreen]
            for (index, color) in colors.enumerated() {
                color.setFill()
                let rect = CGRect(x: 60 + index * 150, y: 110, width: 110, height: 110)
                context.cgContext.fillEllipse(in: rect)
            }

            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 34),
                .foregroundColor: UIColor.white,
                .paragraphStyle: paragraph
            ]
            let text = "BoxPier"
            text.draw(in: CGRect(x: 30, y: 270, width: size.width - 60, height: 50), withAttributes: attributes)
        }
    }

    private static func createDatabase(at url: URL) throws {
        var database: OpaquePointer?
        guard sqlite3_open(url.path, &database) == SQLITE_OK, let database else {
            throw NSError(domain: "SampleDataFactory", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unable to open SQLite database"])
        }
        defer { sqlite3_close(database) }

        let sql = """
        PRAGMA journal_mode = WAL;
        CREATE TABLE IF NOT EXISTS events (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            created_at REAL NOT NULL
        );
        INSERT INTO events (name, created_at) VALUES
            ('App launched', strftime('%s', 'now')),
            ('Sandbox created', strftime('%s', 'now')),
            ('Peertalk ready', strftime('%s', 'now'));
        """

        var errorMessage: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(database, sql, nil, nil, &errorMessage) == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) } ?? "Unknown SQLite error"
            sqlite3_free(errorMessage)
            throw NSError(domain: "SampleDataFactory", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }
}
