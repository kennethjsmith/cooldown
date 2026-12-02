// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Cooldown",
    platforms: [.macOS(.v14)],
    targets: [
        // Menu-bar app: live temperature from a Dab Rite GO over Bluetooth, desktop widget, alerts, device settings.
        .executableTarget(name: "Cooldown", path: "Sources/Cooldown"),
    ]
)
