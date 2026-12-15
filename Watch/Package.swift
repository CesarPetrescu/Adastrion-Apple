// swift-tools-version: 5.9
// SPDX-License-Identifier: GPL-3.0-only
import PackageDescription
let package = Package(name:"WatchClient",platforms:[.watchOS(.v10),.macOS(.v14)],
    targets:[.target(name:"WatchClient"),.testTarget(name:"WatchTests",dependencies:["WatchClient"])])
