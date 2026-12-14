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
    dependencies: [
        // Auto-updates: checks the appcast, downloads, verifies and installs new versions.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
    ],
    targets: [
        // Foundation-only: models, matching, schedules, limits, locks, hosts planning.
        .target(name: "LockedOutCore"),
        // Root daemon: enforcement backstop, /etc/hosts, enforced-mode locks.
        .executableTarget(name: "lockedoutd", dependencies: ["LockedOutCore"]),
        // SwiftUI menu bar app.
        .executableTarget(
            name: "LockedOutApp",
            dependencies: ["LockedOutCore", .product(name: "Sparkle", package: "Sparkle")],
            // Sparkle.framework is embedded in Contents/Frameworks (see scripts/build.sh).
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "LockedOutCoreTests", dependencies: ["LockedOutCore"]),
    ]
)
