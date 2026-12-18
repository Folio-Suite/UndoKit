// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import AppKit
@testable import UndoKit

// Equal sparse attributes in both representations. The paragraph editor can see
// only p7. Index construction and the initial read are outside the capture clock.
@MainActor func measure(_ root: URL) async throws {
    for size in [8192, 131072, 1048576, 4194304] {
        var pages: [Int:String] = [:]
        for index in 0..<(size / 1024) {
            let prefix = index == 7 ? "Rain" : String(index)
            pages[index] = prefix + String(repeating: "x", count: 1023 - prefix.count) + "\n"
        }
        for bounded in [true, false] {
            let name = bounded ? "paragraph" : "whole"
            let dir = root.appendingPathComponent("\(size)-\(name)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            let offset = bounded ? 0 : 7 * 1024
            let base = Ink(text: bounded ? pages[7]! : (0..<pages.count).map { pages[$0]! }.joined(),
                           bold: [offset, offset + 1], emphasis: [offset + 2])
            let desk = try await Desk(dir, initial: base, cap: bounded ? 4096 : 8 * 1024 * 1024)
            let editor = desk.a.view
            let n = desk.session.nativeCoordinator
            guard n.beginChange(attachment: desk.first.id, control: desk.a.control, field: "p7", composing: false)
            else { throw CocoaError(.fileWriteUnknown) }
            editor.textStorage!.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 14),
                                             range: NSRange(location: offset + 2, length: 1))
            // Re-capture exactly the same outstanding change. Each call re-encodes and writes.
            var ms: [Double] = []
            for _ in 0..<7 {
                let tick = DispatchTime.now().uptimeNanoseconds
                desk.a.publish()
                ms.append(Double(DispatchTime.now().uptimeNanoseconds - tick) / 1_000_000)
            }
            print("capture", name, "book", size, "UTF16 read", editor.textStorage!.length,
                  "base bytes", base.bytes.count, "proposal bytes", editor.ink.bytes.count,
                  "journal bytes", desk.evidence?.count ?? 0, "state", desk.session.status.phase,
                  "median ms", String(format: "%.3f", ms.sorted()[3]),
                  "samples", ms.map { String(format: "%.3f", $0) })
            _ = await desk.first.discardDraft()
            await desk.close()
        }
        withExtendedLifetime(pages) {}
    }
}
