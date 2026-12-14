# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'open3'
require 'tmpdir'

abort 'Usage: ruby scripts/modules/access.rb' unless ARGV.empty?

sources = File.expand_path('../../UndoKitPersistence', __dir__)
files = %w[StoreFiles.swift StoreWriterLease.swift StoreMigration.swift MigrationProvenance.swift]
Dir.mktmpdir('undokit-module-access-') do |directory|
  directory = File.realpath(directory)
  compiler = ['xcrun', '--sdk', 'macosx', 'swiftc', '-swift-version', '6', '-package-name', 'UndoKit',
              '-diagnostic-style', 'llvm', '-module-cache-path', File.join(directory, 'ModuleCache')]

  # These production files compile independently of generated Core Data records.
  # StoreMigration itself constructs the internal MigrationProvenance type.
  persistence = File.join(directory, 'UndoKitPersistence.swiftmodule')
  output, status = Open3.capture2e(*compiler, '-emit-module', '-module-name', 'UndoKitPersistence',
                                   '-emit-module-path', persistence, *files.map { |file| File.join(sources, file) })
  abort "Could not compile UndoKitPersistence sources:\n#{output}" unless status.success?

  caller = compiler + ['-typecheck', '-module-name', 'UndoKitBoundaryProbe', '-I', directory]
  allowed = File.join(directory, 'Allowed.swift')
  File.write(allowed, <<~SWIFT)
    import Foundation
    internal import UndoKitPersistence
    func artifacts(at url: URL) -> [URL] { StoreFiles.artifactURLs(at: url) }
  SWIFT
  output, status = Open3.capture2e(*caller, allowed)
  abort "Same-package caller could not use StoreFiles.artifactURLs(at:):\n#{output}" unless status.success?
  puts 'Same-package caller can use StoreFiles.artifactURLs(at:).'

  forbidden = File.join(directory, 'Forbidden.swift')
  File.write(forbidden, <<~SWIFT)
    import Foundation
    internal import UndoKitPersistence
    @MainActor func makeReceipt(from source: URL, to destination: URL) throws {
        _ = try MigrationProvenance(source: source, destination: destination)
    }
  SWIFT
  output, status = Open3.capture2e(*caller, forbidden)
  errors = output.lines.grep(/(?:^| )error:/)
  location = /\A#{Regexp.escape(forbidden)}:4:\d+: error: /
  expected = ["cannot find 'MigrationProvenance' in scope",
              "'MigrationProvenance' is inaccessible due to 'internal' protection level"]
  unless status.exitstatus == 1 && errors.size == 1 && errors.first.match?(location) &&
         expected.include?(errors.first.sub(location, '').strip)
    abort "Expected the same-package caller to be denied construction of MigrationProvenance:\n#{output}"
  end
  puts 'Same-package caller cannot construct the internal MigrationProvenance type.'
end

Dir.mktmpdir('undokit-journal-access-') do |directory|
  sources = Dir.glob(File.expand_path('../../UndoKitDraftJournals/*.swift', __dir__))
  compiler = ['xcrun', '--sdk', 'macosx', 'swiftc', '-swift-version', '6', '-package-name', 'UndoKit',
              '-diagnostic-style', 'llvm', '-module-cache-path', File.join(directory, 'ModuleCache')]
  output, status = Open3.capture2e(*compiler, '-emit-module', '-module-name', 'UndoKitDraftJournals',
                                   '-emit-module-path', File.join(directory, 'UndoKitDraftJournals.swiftmodule'), *sources)
  abort output unless status.success?

  probe = File.join(directory, 'JournalClient.swift')
  File.write(probe, <<~SWIFT)
    import UndoKitDraftJournals
    @MainActor func use(_ field: DraftJournalField) throws { try field.remove() }
    @MainActor func forge() { _ = DraftJournalField.init }
  SWIFT
  output, status = Open3.capture2e(*compiler, '-typecheck', '-module-name', 'JournalClient', '-I', directory, probe)
  errors = output.lines.grep(/: error:/)
  unless status.exitstatus == 1 && errors.size == 1 &&
         errors.first.match?(/JournalClient.swift:3:\d+: error: .*initializer is inaccessible due to '(fileprivate|private)'/)
    abort "Expected construction of a journal field to be inaccessible:\n#{output}"
  end
  puts 'Same-package callers can use a bound journal field but cannot construct one.'
end
