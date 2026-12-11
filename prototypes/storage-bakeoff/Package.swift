// swift-tools-version: 6.0
// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import PackageDescription

let package = Package(
    name: "StorageBakeoff",
    platforms: [.macOS(.v14)],
    dependencies: [.package(name: "UndoKit", path: "../..")],
    targets: [.executableTarget(name: "Bakeoff", dependencies: [.product(name: "UndoKit", package: "UndoKit")])]
)
