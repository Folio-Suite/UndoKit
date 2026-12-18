// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

// Disposable public client. Only the fixture knows what a character style means.
// This tiny ASCII sample uses UTF-16 indexes. It is not a document format.
import Foundation

struct Ink: Codable, Equatable, Sendable, CustomStringConvertible {
    let text: String
    var bold: [Int]
    var emphasis: [Int]
    static let start = Ink(text: "Rain", bold: [0, 1], emphasis: [2])
    var description: String { "\(text) bold=\(bold) emphasis=\(emphasis)" }
}
