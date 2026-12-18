// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

// This separate executable compiles the unmodified package-private journal files.
// No public binding or session is involved here. Each process has the same synthetic IDs.
import Foundation

@main struct Journal {
    @MainActor static func main() throws {
        let args = CommandLine.arguments
        let root = URL(fileURLWithPath: args[2], isDirectory: true)
        let working = UUID(uuidString: "11000000-0000-4000-8000-000000000001")!
        let scope = UUID(uuidString: "22000000-0000-4000-8000-000000000002")!
        let generation = UUID(uuidString: "33000000-0000-4000-8000-000000000003")!
        let payloadLimit = 8 * 1024 * 1024
        let mapping = DraftFieldMapping(field: "paragraph", mapping: "rain.1", codec: "ink",
                                        configuration: Data(), version: 1)
        let directory = try DraftJournalDirectory.discover(root: root, workingIdentity: working,
            scope: scope, generation: generation, maximumBytes: payloadLimit * 4)
        let binding = try directory.bind(mapping, maxPayloadBytes: payloadLimit, maxMembers: 100,
            decode: { try JSONDecoder().decode(Ink.self, from: $0) })
        let revision = Data("42".utf8)
        let name = mapping.field.utf8.map { String(format: "%02x", $0) }.joined() + ".json"
        let url = root.appendingPathComponent(working.uuidString).appendingPathComponent(scope.uuidString)
            .appendingPathComponent(name)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        func capture(_ value: Ink, _ proposal: Ink) throws {
            try binding.handle.capture(DraftCapture(base: encoder.encode(value), revision: revision,
                proposed: encoder.encode(proposal), composing: false, prepared: nil, rejected: false))
        }
        switch args[1] {
        case "leave":
            var styled = Ink.start
            styled.bold = [0, 1, 2, 3]
            try capture(.start, styled)
            print("journal left before prepare", styled)
        case "read":
            guard let draft = binding.restored else { throw CocoaError(.fileReadCorruptFile) }
            print("fresh process", draft.base, "=>", draft.proposed,
                  "revision", String(decoding: draft.journal.revision, as: UTF8.self),
                  "prepared", draft.journal.prepared != nil)
            try binding.handle.remove()
        case "size":
            // Change one glyph's weight. Hold attribute complexity constant across lengths.
            for size in [1024, 65536, 1048576, 8388608] {
                let value = Ink(text: String(repeating: "x", count: size), bold: [0], emphasis: [2])
                var proposal = value
                proposal.bold.append(1)
                let old = try? Data(contentsOf: url)
                let encoded = try encoder.encode(proposal)
                do {
                    var times: [Double] = []
                    for _ in 0..<7 {
                        let start = DispatchTime.now().uptimeNanoseconds
                        try capture(value, proposal)
                        times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
                    }
                    let bytes = try Data(contentsOf: url).count
                    print("characters", size, "proposed bytes", encoded.count, "file bytes", bytes,
                          "median ms", String(format: "%.3f", times.sorted()[3]))
                } catch DraftJournalEntryError.capacity {
                    let current = try Data(contentsOf: url)
                    print("characters", size, "proposed bytes", encoded.count, "capacity, prior intact", old == current)
                }
            }
            try binding.handle.remove()
        default: throw CocoaError(.fileReadUnsupportedScheme)
        }
    }
}
