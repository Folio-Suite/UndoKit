// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

// This comparison runs the same 1,000-group fixture on the Mac and phone with
// the device budget. The release qualification runner keeps its own budgets.
@main @MainActor
private struct CoreDataPruningProbe {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 4, let seed = Int(args[3]) else { throw ScaleFailure.assertion("Expected phase path seed") }
        let directory = URL(fileURLWithPath: args[2])
        let data: Data
        if args[1] == "create" {
            let report = try await ScaleWorkload.create(directory: directory, groups: 1000, seed: seed, budgets: .device)
            data = try JSONEncoder().encode(report)
        } else if args[1] == "reopen" {
            let report = try await ScaleWorkload.reopen(directory: directory)
            data = try JSONEncoder().encode(report)
        } else { throw ScaleFailure.assertion("Unknown phase") }
        print(String(decoding: data, as: UTF8.self))
    }
}
