// swift-tools-version: 5.9
// SPDX-License-Identifier: GPL-3.0-only
import PackageDescription

let package = Package(
    name: "AdastrionClient",
    platforms: [.iOS(.v17), .macOS(.v14)],
    // AdastrionHost rides in the app's one product so the Mac app can import it without another package reference.
    products: [.library(name: "AdastrionClient", targets: ["AdastrionClient", "AdastrionHost"])],
    // CryptoKit on Apple platforms; swift-crypto provides the same API on Linux only.
    // SwiftMath (MIT; its bundled math fonts are OFL/GUST) draws LaTeX on Apple platforms only, pinned exactly.
    // ponytail: its ~7 MB of fonts also ride in the share extension, which links this product; give the app its own product if size matters.
    dependencies: [.package(url: "https://github.com/apple/swift-crypto.git", "3.9.0"..<"4.0.0"),
                   .package(url: "https://github.com/swiftlang/swift-markdown.git", exact: "0.6.0"),
                   .package(url: "https://github.com/mgriebling/SwiftMath.git", exact: "1.7.3")],
    targets: [
        .target(name: "AdastrionClient", dependencies: [
            .product(name: "Markdown", package: "swift-markdown"),
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
            .product(name: "SwiftMath", package: "SwiftMath", condition: .when(platforms: [.iOS, .macOS]))
        ]),
        .target(name: "AdastrionHost", dependencies: [
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux]))
        ], resources: [.copy("Pi")]),
        .executableTarget(name: "adastrion-host", dependencies: ["AdastrionHost"]),
        .testTarget(name: "AdastrionClientTests", dependencies: ["AdastrionClient"]),
        // App/Workspace.swift, linked in, against a stub Core: delivery, sign-out and membership races.
        // Linux: libswiftObservation.so references swift::threading::fatal, which no runtime library exports.
        .testTarget(name: "AppWorkspaceTests", dependencies: ["AdastrionClient"],
                    linkerSettings: [.unsafeFlags(["-Xlinker", "--allow-shlib-undefined"], .when(platforms: [.linux]))]),
        .testTarget(name: "AdastrionHostTests", dependencies: ["AdastrionHost"])
    ]
)
