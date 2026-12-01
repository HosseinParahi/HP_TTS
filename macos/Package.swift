// swift-tools-version:5.10
import PackageDescription
import Foundation

// Native libraries are fetched into vendor/ by scripts/fetch-deps.sh (not committed).
let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let vendorLib = "\(here)/vendor/lib"

let nativeLinker: [LinkerSetting] = [
    .unsafeFlags([
        "-L\(vendorLib)",
        // dev builds find the dylibs in vendor/lib; the .app finds them in Contents/Frameworks
        "-Xlinker", "-rpath", "-Xlinker", vendorLib,
        "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
    ]),
    .linkedLibrary("onnxruntime"),
    .linkedLibrary("espeak-ng"),
]

let package = Package(
    name: "ReadAloud",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ReadAloud", targets: ["ReadAloud"]),
        .executable(name: "readaloud-cli", targets: ["ReadAloudCLI"]),
    ],
    targets: [
        .systemLibrary(name: "COnnxRuntime", path: "Sources/COnnxRuntime"),
        .systemLibrary(name: "CEspeak", path: "Sources/CEspeak"),
        .target(
            name: "ReadAloudCore",
            dependencies: ["COnnxRuntime", "CEspeak"],
            swiftSettings: [.unsafeFlags(["-I\(here)/vendor/include"])],
            linkerSettings: nativeLinker
        ),
        .executableTarget(
            name: "ReadAloud",
            dependencies: ["ReadAloudCore"],
            swiftSettings: [.unsafeFlags(["-I\(here)/vendor/include"])],
            linkerSettings: nativeLinker + [.linkedFramework("Carbon"), .linkedFramework("AppKit")]
        ),
        .executableTarget(
            name: "ReadAloudCLI",
            dependencies: ["ReadAloudCore"],
            swiftSettings: [.unsafeFlags(["-I\(here)/vendor/include"])],
            linkerSettings: nativeLinker
        ),
        .testTarget(
            name: "ReadAloudCoreTests",
            dependencies: ["ReadAloudCore", "ReadAloud"],
            swiftSettings: [.unsafeFlags(["-I\(here)/vendor/include"])],
            linkerSettings: nativeLinker
        ),
    ]
)
