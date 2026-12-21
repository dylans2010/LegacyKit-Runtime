// swift-tools-version: 5.9
import Foundation
import PackageDescription

// LegacyKit wraps the iDared32bit (touchHLE-derived) 32-bit iOS application
// emulator. The Rust runtime is built out-of-band by Scripts/build-xcframework.sh
// into Runtime/LegacyCore.xcframework. A committed stub XCFramework
// (Scripts/build-stub.sh) occupies that path until the real runtime is built,
// so this package always resolves its binary target; runtime APIs detect the
// stub via legacykit_runtime_version() and report `.runtimeUnavailable`.

let targets: [Target] = [
    .target(
        name: "LegacyCore",
        path: "Sources/LegacyCore"
    ),
    .target(
        name: "LegacyPackaging",
        dependencies: [
            .product(name: "Zip", package: "Zip"),
            "LegacyCore"
        ],
        path: "Sources/LegacyPackaging"
    ),
    .target(
        name: "LegacyRuntimeC",
        path: "Sources/LegacyRuntimeC",
        // Frameworks/libs the vendored SDL2 code references (game
        // controller input, Bluetooth HID, haptics, iconv). Propagated to
        // clients; all exist on both iOS and macOS.
        linkerSettings: [
            .linkedFramework("GameController"),
            .linkedFramework("CoreBluetooth"),
            .linkedFramework("CoreHaptics"),
            .linkedLibrary("iconv")
        ]
    ),
    .target(
        name: "LegacyRuntime",
        dependencies: [
            "LegacyCore",
            "LegacyPackaging",
            "LegacyRuntimeC",
            "LegacyRuntimeCore",
            .product(name: "Zip", package: "Zip")
        ],
        path: "Sources/LegacyRuntime"
    ),
    .binaryTarget(
        name: "LegacyRuntimeCore",
        path: "Runtime/LegacyCore.xcframework"
    ),
]

let package = Package(
    name: "LegacyKit",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(name: "LegacyKit", targets: ["LegacyKit"]),
        .library(name: "LegacyCore", targets: ["LegacyCore"]),
        .library(name: "LegacyPackaging", targets: ["LegacyPackaging"]),
        .library(name: "LegacyRuntime", targets: ["LegacyRuntime"])
    ],
    dependencies: [
        .package(url: "https://github.com/marmelroy/Zip", exact: "2.1.2")
    ],
    targets: targets + [
        .target(
            name: "LegacyKit",
            dependencies: [
                "LegacyCore",
                "LegacyPackaging",
                "LegacyRuntime"
            ],
            path: "Sources/LegacyKit"
        ),
        .testTarget(
            name: "LegacyKitTests",
            dependencies: [
                "LegacyKit",
                "LegacyCore",
                "LegacyPackaging",
                "LegacyRuntime"
            ],
            path: "Tests/LegacyKitTests"
        )
    ]
)
