// swift-tools-version: 5.9
//  AlohaCore only.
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
    name: "AlohaCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v13),
    ],
    products: [
        .library(name: "AlohaCore", targets: ["AlohaCore"]),
    ],
    targets: [
        // Linux only: the system SQLite3 module. This VM's Swift and
        // the CI ubuntu-24.04 runner have the libsqlite3 runtime but
        // no `SQLite3` Swift module and no sqlite3.h header, so
        // `Database.swift` imports `CSQLite3` there (see its header
        // comment). The header comes from libsqlite3-dev, installed
        // in the core-linux CI job; on Apple platforms the SDK's
        // `SQLite3` module is used and this target is not linked.
        .systemLibrary(
            name: "CSQLite3",
            path: "Sources/CSQLite3",
            pkgConfig: "sqlite3",
            providers: [.apt(["libsqlite3-dev"])]
        ),
        // The sound engine's C kernel (1.0.106): Yingxia's
        // `MusicSound.c/.h` from its TVMedia target, alone — the
        // equalizer/effects/levelling/crossfade DSP and the
        // BS.1770 loudness meter. The core's equalizer design
        // calls its response functions, so it builds and tests
        // on Linux too (the header carries the AudioBufferList
        // layouts off Apple platforms; no audio is tapped there).
        .target(
            name: "AlohaSoundC",
            path: "Sources/AlohaSoundC",
            publicHeadersPath: "include",
            cSettings: [.define("_GNU_SOURCE")],
            linkerSettings: [.linkedLibrary("m", .when(platforms: [.linux]))]
        ),
        .target(
            name: "AlohaCore",
            dependencies: [
                "AlohaSoundC",
                .target(name: "CSQLite3", condition: .when(platforms: [.linux])),
            ],
            path: "Sources/YTPlaylistCore"
        ),
        .testTarget(
            name: "AlohaCoreTests",
            dependencies: ["AlohaCore", "AlohaSoundC"],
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
