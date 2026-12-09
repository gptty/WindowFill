// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "WindowFill",
    platforms: [.macOS(.v12)],
    products: [.executable(name: "windowfill", targets: ["WindowFill"])],
    targets: [
        .executableTarget(name: "WindowFill")
    ]
)
