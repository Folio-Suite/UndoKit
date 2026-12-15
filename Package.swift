// swift-tools-version: 6.0
// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import PackageDescription

let package = Package(
    name: "UndoKit",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "UndoKit", type: .dynamic, targets: ["UndoKit"])],
    targets: [
        .target(name: "UndoKit", dependencies: ["UndoKitPersistence", "UndoKitDraftJournals", "UndoKitHistoryIntegrity"], path: "UndoKit"),
        .target(name: "UndoKitPersistence", path: "UndoKitPersistence", resources: [.process("Resources")]),
        .target(name: "UndoKitDraftJournals", path: "UndoKitDraftJournals"),
        .target(name: "UndoKitHistoryIntegrity", path: "UndoKitHistoryIntegrity"),
        .target(name: "ScaleWorkload", dependencies: ["UndoKit"], path: "scripts/scale/Workload"),
        .executableTarget(name: "ScaleProbe", dependencies: ["ScaleWorkload"], path: "scripts/scale/Probe"),
        .testTarget(name: "UndoKitPersistenceTests", dependencies: ["UndoKitPersistence"],
                    path: "UndoKitPersistenceTests"),
        .testTarget(name: "UndoKitDraftJournalsTests", dependencies: ["UndoKitDraftJournals"],
                    path: "UndoKitDraftJournalsTests"),
        .testTarget(name: "UndoKitHistoryIntegrityTests", dependencies: ["UndoKitHistoryIntegrity"],
                    path: "UndoKitHistoryIntegrityTests"),
        .testTarget(name: "UndoKitTests", dependencies: ["UndoKit", "ScaleWorkload"], path: "UndoKitTests",
                    resources: [.copy("Fixtures")])
    ],
    swiftLanguageModes: [.v6]
)
