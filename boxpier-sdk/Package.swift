// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "BoxPierKit",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(name: "SandboxProtocol", targets: ["SandboxProtocol"]),
        .library(name: "SandboxExplorer", targets: ["SandboxExplorer"]),
        .library(name: "SandboxClient", targets: ["SandboxClient"]),
        .library(name: "SandboxBackup", targets: ["SandboxBackup"]),
        .library(name: "ZIPFoundation", targets: ["ZIPFoundation"]),
        .library(name: "Peertalk", targets: ["Peertalk"])
    ],
    targets: [
        .target(
            name: "Peertalk",
            path: "Sources/Peertalk",
            publicHeadersPath: "include/peertalk",
            cSettings: [
                .headerSearchPath("include"),
                .headerSearchPath("include/peertalk")
            ]
        ),
        .target(
            name: "SandboxProtocol",
            path: "Sources/SandboxProtocol"
        ),
        .target(
            name: "ZIPFoundation",
            path: "Sources/ZIPFoundation",
            resources: [
                .process("Resources/PrivacyInfo.xcprivacy")
            ]
        ),
        .target(
            name: "SandboxExplorer",
            dependencies: [
                "SandboxProtocol",
                "Peertalk",
                "ZIPFoundation"
            ],
            path: "Sources/SandboxExplorer"
        ),
        .target(
            name: "SandboxClient",
            dependencies: [
                "SandboxProtocol",
                "Peertalk"
            ],
            path: "Sources/SandboxClient"
        ),
        .target(
            name: "SandboxBackup",
            dependencies: [
                "SandboxClient",
                "SandboxProtocol",
                "ZIPFoundation"
            ],
            path: "Sources/SandboxBackup"
        ),
        .testTarget(
            name: "BoxPierKitTests",
            dependencies: [
                "SandboxProtocol",
                "SandboxExplorer",
                "SandboxClient",
                "SandboxBackup",
                "ZIPFoundation"
            ],
            path: "Tests/BoxPierKitTests"
        )
    ],
    swiftLanguageVersions: [.v5]
)
