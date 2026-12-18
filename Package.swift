// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "apple-messages-mcp",
    platforms: [.macOS("27.0")],
    targets: [
        .target(name: "MessagesMCPCore"),
        .executableTarget(
            name: "apple-messages-mcp",
            dependencies: ["MessagesMCPCore"],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Resources/Info.plist",
                ])
            ]
        ),
        .testTarget(name: "MessagesMCPCoreTests", dependencies: ["MessagesMCPCore"]),
    ]
)
