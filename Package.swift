// swift-tools-version: 6.0
import PackageDescription

let sparkle: Target.Dependency = .product(name: "Sparkle", package: "Sparkle")

let package = Package(
    name: "Paperboat",
    platforms: [.macOS(.v15)],
    dependencies: [
        // Updates for the Mac app (Paperboat Host is updated with it).
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1"),
    ],
    targets: [
        // Declarations for the few private system interfaces Paperboat depends on.
        .target(name: "PaperboatPrivate", path: "Sources/PaperboatPrivate", publicHeadersPath: "include"),
        // Wire protocol and everything both ends share.
        .target(name: "PaperboatKit"),
        // What every client shares: the connection to a host, decoding, sound.
        .target(name: "PaperboatClientKit", dependencies: ["PaperboatKit"]),
        // Runs on the Mac that owns the windows: Paperboat Host, which Paperboat
        // carries inside its bundle and starts once sharing is on.
        // PeerTalk's USB hub (github.com/rsms/peertalk, MIT, unchanged; see its
        // README.md): how a Mac reaches a port on an iPhone or iPad connected
        // by cable, through usbmuxd.
        .target(name: "PeerTalkUSB", exclude: ["LICENSE.txt", "README.md"], publicHeadersPath: "include"),
        // The Mac's end of a cable to an iPhone or iPad, in Paperboat Host and the mock.
        .target(name: "PaperboatWired", dependencies: ["PaperboatKit", "PeerTalkUSB"]),
        .executableTarget(name: "PaperboatHost", dependencies: ["PaperboatKit", "PaperboatPrivate", "PaperboatWired"]),
        // Runs on the Mac you sit at.
        .executableTarget(name: "Paperboat", dependencies: ["PaperboatKit", "PaperboatClientKit", sparkle]),
        // One icon in the Dock for one remote app; started by Paperboat, which
        // carries it inside its bundle.
        .executableTarget(name: "PaperboatDockTile"),
        // A stand-in for a host that needs no second Mac and no permissions:
        // made-up windows that draw what they are sent.
        .executableTarget(name: "PaperboatMock", dependencies: ["PaperboatKit", "PaperboatWired"]),
        // Test target app: shows a known picture and logs every event it receives.
        .executableTarget(name: "PaperboatProbe", dependencies: ["PaperboatKit"]),
        .testTarget(name: "PaperboatKitTests", dependencies: ["PaperboatKit"]),
        .testTarget(name: "PaperboatClientKitTests", dependencies: ["PaperboatClientKit"]),
        .testTarget(name: "PaperboatWiredTests", dependencies: ["PaperboatWired", "PaperboatClientKit"]),
    ],
    swiftLanguageModes: [.v5]
)
