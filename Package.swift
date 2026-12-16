// swift-tools-version:5.10
//
// AutoCut — removes pauses and filler words ("um", "uh") from a Final Cut Pro project.
//
// Targets:
//   AutoCutCore  – the library: FCPXML editing, silence detection, cut planning,
//                  audio loading (AVFoundation) and transcription (WhisperKit).
//   autocut      – a command-line tool for testing without the Final Cut extension.
//
// On macOS the package pulls in WhisperKit (argmax-oss-swift). On Linux it builds
// without it, which is only useful for running the unit tests of the pure logic.

import PackageDescription

#if os(macOS)
let packageDependencies: [Package.Dependency] = [
    .package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.11.0"),
    .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", exact: "1.1.1"),
]
let coreDependencies: [Target.Dependency] = [
    .product(name: "WhisperKit", package: "argmax-oss-swift"),
]
// Compiles Extension/AutoCutPanel.swift on its own so CI catches errors in the
// Final Cut panel too. (In Xcode the file is added to the extension target instead.)
let macOnlyTargets: [Target] = [
    .target(name: "AutoCutPanelCheck", dependencies: ["AutoCutCore"],
            path: "Extension", exclude: ["AutoCutExtension.entitlements"],
            sources: ["AutoCutPanel.swift"]),
    .executableTarget(name: "AutoCutDesktop", dependencies: [
        "AutoCutPanelCheck", .product(name: "Sparkle", package: "Sparkle"),
    ], linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
]
#else
let packageDependencies: [Package.Dependency] = []
let coreDependencies: [Target.Dependency] = []
let macOnlyTargets: [Target] = []
#endif

let package = Package(
    name: "AutoCut",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AutoCutCore", targets: ["AutoCutCore"]),
        .executable(name: "autocut", targets: ["autocut"]),
    ],
    dependencies: packageDependencies,
    targets: [
        .target(name: "AutoCutCore", dependencies: coreDependencies),
        .executableTarget(name: "autocut", dependencies: ["AutoCutCore"]),
        .testTarget(name: "AutoCutCoreTests", dependencies: ["AutoCutCore"]),
    ] + macOnlyTargets
)
