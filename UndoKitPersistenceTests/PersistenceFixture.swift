// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import UndoKitPersistence

func persistenceDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Persistence-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    return directory
}

@MainActor func readProvenance(at url: URL) throws -> Data? {
    let reader = try HistoryDatabase(at: url, readOnly: true)
    defer { try? reader.close() }
    return reader.migrationProvenance
}

@MainActor func writeDatabase(at url: URL, provenance: Data) throws {
    let writer = try HistoryDatabase(at: url, readOnly: false, standalone: true)
    try writer.setMigrationProvenance(provenance)
    try writer.context.save()
    try writer.close()
}
