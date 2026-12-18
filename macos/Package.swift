// swift-tools-version: 5.10
// Quran Align Studio for macOS.
//
// `StudioCore` holds everything that is not UI (finding and running the engine, reading its
// progress events, output formats and the custom-format preview), so it can be unit tested
// with `swift test`. `QuranAlignStudio` is the SwiftUI app. Open this file in Xcode to run
// it, or generate a full app project with XcodeGen from project.yml (see README).
import PackageDescription

let package = Package(
    name: "QuranAlignStudio",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "QuranAlignStudio", targets: ["QuranAlignStudio"]),
        .library(name: "StudioCore", targets: ["StudioCore"]),
    ],
    targets: [
        .target(name: "StudioCore"),
        .executableTarget(name: "QuranAlignStudio", dependencies: ["StudioCore"]),
        .testTarget(name: "StudioCoreTests", dependencies: ["StudioCore"]),
    ]
)
