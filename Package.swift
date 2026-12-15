// swift-tools-version: 6.0
import PackageDescription

let sparkle: Target.Dependency = .product(name: "Sparkle", package: "Sparkle")

let package = Package(
    name: "Ferry",
    platforms: [.macOS(.v15)],
    dependencies: [
        // Updates for the Mac app (Ferry Host is updated with it).
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1"),
    ],
    targets: [
        // Declarations for the few private system interfaces Ferry depends on.
        .target(name: "FerryPrivate", path: "Sources/FerryPrivate", publicHeadersPath: "include"),
        // Wire protocol and everything both ends share.
        .target(name: "FerryKit"),
        // What every client shares: the connection to a host, decoding, sound.
        .target(name: "FerryClientKit", dependencies: ["FerryKit"]),
        // Runs on the Mac that owns the windows: Ferry Host, which Ferry
        // carries inside its bundle and starts once sharing is on.
        .executableTarget(name: "FerryHost", dependencies: ["FerryKit", "FerryPrivate"]),
        // Runs on the Mac you sit at.
        .executableTarget(name: "Ferry", dependencies: ["FerryKit", "FerryClientKit", sparkle]),
        // One icon in the Dock for one remote app; started by Ferry, which
        // carries it inside its bundle.
        .executableTarget(name: "FerryDockTile"),
        // A stand-in for a host that needs no second Mac and no permissions:
        // made-up windows that draw what they are sent.
        .executableTarget(name: "FerryMock", dependencies: ["FerryKit"]),
        // Test target app: shows a known picture and logs every event it receives.
        .executableTarget(name: "FerryProbe", dependencies: ["FerryKit"]),
        .testTarget(name: "FerryKitTests", dependencies: ["FerryKit"]),
        .testTarget(name: "FerryClientKitTests", dependencies: ["FerryClientKit"]),
    ],
    swiftLanguageModes: [.v5]
)
