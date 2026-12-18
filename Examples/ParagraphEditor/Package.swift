// swift-tools-version: 6.0
// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import PackageDescription

let package = Package(
    name: "ParagraphEditor",
    platforms: [.macOS(.v14)],
    dependencies: [.package(name: "UndoKit", path: "../..")],
    targets: [
        .executableTarget(name: "ParagraphEditor", dependencies: [.product(name: "UndoKit", package: "UndoKit")]),
        .testTarget(name: "ParagraphEditorTests", dependencies: [
            "ParagraphEditor", .product(name: "UndoKit", package: "UndoKit")
        ])
    ],
    swiftLanguageModes: [.v6]
)
