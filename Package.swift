// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LockedOut",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "LockedOutCore", targets: ["LockedOutCore"]),
        .executable(name: "lockedoutd", targets: ["lockedoutd"]),
        .executable(name: "LockedOut", targets: ["LockedOutApp"]),
    ],
    targets: [
        // Foundation-only: models, matching, schedules, limits, locks, hosts planning.
        .target(name: "LockedOutCore"),
        // Root daemon: enforcement backstop, /etc/hosts, enforced-mode locks.
        .executableTarget(name: "lockedoutd", dependencies: ["LockedOutCore"]),
        // SwiftUI menu bar app.
        .executableTarget(name: "LockedOutApp", dependencies: ["LockedOutCore"]),
        .testTarget(name: "LockedOutCoreTests", dependencies: ["LockedOutCore"]),
    ]
)
