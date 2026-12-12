# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require "json"
require "open3"
require "tmpdir"

platform, search_flag, products, architecture = ARGV
unless %w[macos ios-simulator].include?(platform) && %w[-I -F].include?(search_flag) &&
       products && %w[arm64 x86_64].include?(architecture)
  abort "Usage: ruby scripts/consumer/check-public-surface.rb <macos|ios-simulator> <-I|-F> <products> <arm64|x86_64>"
end

sdk_name, platform_triple = platform == "macos" ? %w[macosx macosx14.0] : %w[iphonesimulator ios17.0-simulator]
sdk, status = Open3.capture2e("xcrun", "--sdk", sdk_name, "--show-sdk-path")
abort sdk unless status.success?

Dir.mktmpdir("undokit-symbol-graph-") do |directory|
  module_cache = ENV.fetch("CLANG_MODULE_CACHE_PATH", File.join(directory, "ModuleCache"))
  output, status = Open3.capture2e(
    "xcrun", "swift-symbolgraph-extract", "-module-name", "UndoKit", "-target", "#{architecture}-apple-#{platform_triple}",
    "-sdk", sdk.strip, search_flag, products, "-minimum-access-level", "public", "-skip-synthesized-members",
    "-module-cache-path", module_cache, "-output-dir", directory)
  abort output unless status.success?

  symbols = Dir.glob(File.join(directory, "UndoKit*.symbols.json")).flat_map do |graph|
    JSON.parse(File.read(graph)).fetch("symbols")
  end
  abort "UndoKit public symbol graph is empty" if symbols.empty?
  aliases = symbols.map do |symbol|
    next unless symbol.fetch("kind").fetch("identifier") == "swift.typealias"

    name = symbol.fetch("names").fetch("title")
    name if name.match?(/\AHistory(?:FoundationFrameworkSet|CoreDataFrameworkManagedObject|\w+RecordCoreDataPropertiesSet)\z/)
  end.compact
  abort "UndoKit exports generated Core Data aliases: #{aliases.uniq.sort.join(', ')}" unless aliases.empty?
  puts "UndoKit public symbol graph has no generated Core Data aliases"
end
