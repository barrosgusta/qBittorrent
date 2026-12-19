// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "QBittorrentMac",
    platforms: [.macOS(.v27)],
    products: [.executable(name: "QBittorrentMac", targets: ["QBittorrentMac"])],
    targets: [
        .target(name: "QBTCore"),
        .executableTarget(name: "QBittorrentMac", dependencies: ["QBTCore"]),
        .testTarget(name: "QBTCoreTests", dependencies: ["QBTCore"]),
        .testTarget(name: "QBittorrentMacTests", dependencies: ["QBTCore", "QBittorrentMac"]),
    ]
)
