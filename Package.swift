// swift-tools-version: 5.9
//  YTPlaylistCore only.
//
//  This package covers ONLY the pure-Swift core (Sources/YTPlaylistCore)
//  and its tests, so it can be built and tested on Linux / macOS without
//  Xcode and without the Gnoix host.
//
//  The full plugin target (Sources/YTPlaylistPlugin) imports
//  GnoixPluginKit, SwiftUI and AVKit and is built with the Xcode project
//  (YTPlaylistPlugin.xcodeproj), linking GnoixPluginKit from a checked-out
//  Gnoix repo. It is deliberately NOT a SwiftPM target: GnoixPluginKit is
//  supplied by the host app, not by a package, and the host loads the
//  plugin as a dynamic framework, not as a package product.
import PackageDescription

let package = Package(
    name: "YTPlaylistCore",
    platforms: [
        .iOS(.v16),
        .macOS(.v13),
    ],
    products: [
        .library(name: "YTPlaylistCore", targets: ["YTPlaylistCore"]),
    ],
    targets: [
        .target(
            name: "YTPlaylistCore",
            path: "Sources/YTPlaylistCore"
        ),
        .testTarget(
            name: "YTPlaylistCoreTests",
            dependencies: ["YTPlaylistCore"],
            path: "Tests/YTPlaylistCoreTests",
            resources: [
                // Single file, not the whole Fixtures directory: copying
                // a directory resource fails on this Linux SwiftPM with
                // a permissions error (EPERM) during `swift test`.
                .copy("Fixtures/browse-page1.json"),
            ]
        ),
    ]
)
