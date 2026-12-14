// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MicPin",
    platforms: [.macOS("14.2")],
    targets: [
        .executableTarget(
            name: "MicPin",
            path: "Sources/MicPin",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("IOBluetooth"),
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("ServiceManagement"),
            ]
        )
    ]
)
