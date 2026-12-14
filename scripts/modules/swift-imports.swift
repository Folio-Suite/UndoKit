// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import SwiftDiagnostics
import SwiftParser
import SwiftParserDiagnostics
import SwiftSyntax

struct DirectImport: Encodable {
    let module: String
    let line: Int
}

final class ImportVisitor: SyntaxVisitor {
    private let locations: SourceLocationConverter
    private(set) var imports: [DirectImport] = []

    init(file: String, syntax: SourceFileSyntax) {
        locations = SourceLocationConverter(fileName: file, tree: syntax)
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ node: ImportDeclSyntax) -> SyntaxVisitorContinueKind {
        if let module = node.path.first?.name.text {
            let name = module.trimmingCharacters(in: CharacterSet(charactersIn: "`"))
            imports.append(DirectImport(module: name, line: node.startLocation(converter: locations).line))
        }
        return .skipChildren
    }
}

var inventory: [String: [DirectImport]] = [:]
for file in CommandLine.arguments.dropFirst() {
    let syntax = Parser.parse(source: try String(contentsOfFile: file, encoding: .utf8))
    // Visit every compilation branch before evaluating platform or feature flags.
    if syntax.hasError {
        let diagnostics = ParseDiagnosticsGenerator.diagnostics(for: syntax)
        let message = DiagnosticsFormatter.annotatedSource(tree: syntax, diags: diagnostics)
        FileHandle.standardError.write(Data("\(file)\n\(message)\n".utf8))
        exit(EXIT_FAILURE)
    }
    let visitor = ImportVisitor(file: file, syntax: syntax)
    visitor.walk(syntax)
    inventory[file] = visitor.imports
}
FileHandle.standardOutput.write(try JSONEncoder().encode(inventory))
