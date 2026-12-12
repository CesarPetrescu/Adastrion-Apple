// swift-tools-version: 5.9
// SPDX-License-Identifier: GPL-3.0-only
import PackageDescription

let package = Package(
    name: "AdastrionClient",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "AdastrionClient", targets: ["AdastrionClient"])],
    targets: [
        .target(name: "AdastrionClient"),
        .testTarget(name: "AdastrionClientTests", dependencies: ["AdastrionClient"])
    ]
)
