# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require "fileutils"
require "json"
require "optparse"
require "open3"
require "tmpdir"
require_relative "public-api-inventory"

platform, search_flag, products, architecture = ARGV.shift(4)
platforms = {"macos" => %w[macosx macosx14.0], "ios-device" => %w[iphoneos ios17.0],
             "ios-simulator" => %w[iphonesimulator ios17.0-simulator]}
require_interface = false
write_inventory = check_inventory = nil
options = OptionParser.new do |parser|
  parser.banner = "Usage: ruby scripts/consumer/check-public-surface.rb <macos|ios-device|ios-simulator> <-I|-F> <products> <arm64|x86_64> [options]"
  parser.on("--require-interface", "Require the distributed public Swift interface (-F only)") { require_interface = true }
  parser.on("--write-api-inventory PATH", "Write the current public declaration inventory") { |path| write_inventory = path }
  parser.on("--check-api-inventory PATH", "Compare the current public declaration inventory with PATH") { |path| check_inventory = path }
end
begin
  options.parse!
rescue OptionParser::ParseError => error
  abort "#{error.message}\n#{options}"
end
unless platforms.key?(platform) && %w[-I -F].include?(search_flag) &&
       products && %w[arm64 x86_64].include?(architecture) && ARGV.empty? &&
       (!require_interface || search_flag == "-F") && !(write_inventory && check_inventory)
  abort options.to_s
end

sdk_name, platform_triple = platforms.fetch(platform)
sdk, status = Open3.capture2e("xcrun", "--sdk", sdk_name, "--show-sdk-path")
abort sdk unless status.success?

def verify_hidden!(compiler, directory, filename, imported_module, probes, allow_missing_module: false)
  path = File.join(directory, filename)
  File.write(path, (["import #{imported_module}"] + probes.map(&:first)).join("\n") + "\n")
  output, status = Open3.capture2e(*compiler, path)
  abort "#{imported_module} unexpectedly allowed access to persistence declarations" if status.success?

  # Require the promised visibility failure for each declaration. A broken
  # import, a malformed probe, or an error on another declaration cannot pass.
  diagnostics = output.scan(/^#{Regexp.escape(path)}:(\d+):\d+: error: (.*)$/)
  missing = [["1", "no such module '#{imported_module}'"]]
  return false if allow_missing_module && diagnostics == missing

  unverified = probes.each_with_index.reject do |(_, diagnostic), index|
    diagnostics.any? { |line, message| line == (index + 2).to_s && diagnostic.match?(message) }
  end
  unless unverified.empty? && diagnostics.size == probes.size
    declarations = unverified.map { |(probe, _), _| probe }.join("\n")
    abort "Unexpected visibility diagnostics for #{imported_module}. Unverified declarations:\n#{declarations}\n#{output}"
  end
  true
end

modules = JSON.parse(File.read(File.expand_path("../modules/policy.json", __dir__)))
private_names = modules.keys.reject { |name| name == "UndoKit" || name.end_with?("Tests") }
private_module = /\b(?:#{Regexp.union(private_names)})\b/

record_types = %w[
  HistoryScopeRecord HistoryOperationRecord HistoryActionRecord HistoryCheckpointRecord
  HistoryStoreRecord HistoryGapRecord HistoryHoldRecord HistoryResourceRecord
  HistoryRetiredCommandRecord HistoryCleanupRecord
]
private_types = %w[
  HistoryDatabase HistoryDatabaseError HistoryManagedRecord HistoryRecords StoreMigration StoreFiles
] + record_types
aliases = %w[HistoryFoundationFrameworkSet HistoryCoreDataFrameworkManagedObject] +
  record_types.map { |name| "#{name}CoreDataPropertiesSet" }
type_probes = (private_types + aliases).each_with_index.map do |name, index|
  ["typealias Forbidden#{index} = #{name}",
   /\A(?:cannot find type '#{name}' in scope|'#{name}' is inaccessible due to '(?:package|internal|fileprivate|private)' protection level)\z/]
end

Dir.mktmpdir("undokit-public-surface-") do |directory|
  target = "#{architecture}-apple-#{platform_triple}"
  module_cache = ENV.fetch("CLANG_MODULE_CACHE_PATH", File.join(directory, "ModuleCache"))
  compiler = ["xcrun", "swiftc", "-typecheck", "-swift-version", "6", "-module-name", "UndoKitSurfaceProbe",
              "-package-name", "UndoKitSurfaceProbe", "-diagnostic-style", "llvm", "-target", target, "-sdk", sdk.strip,
              "-module-cache-path", module_cache]
  direct_compiler = search_flag == "-F" ? compiler + ["-F", products, "-I", products] : compiler + ["-I", products]

  if search_flag == "-F"
    # Consumers receive the framework's Swift module. Resolve it without
    # sibling build products, which an archive or installation may omit.
    module_path = File.join("UndoKit.framework", "Modules", "UndoKit.swiftmodule")
    source_module = File.join(products, module_path)
    abort "UndoKit's Swift module is missing from #{products}" unless File.directory?(source_module)

    isolated_module = File.join(directory, module_path)
    FileUtils.mkdir_p(isolated_module)
    Dir.children(source_module).each do |entry|
      path = File.join(source_module, entry)
      next unless File.file?(path)
      next if path.end_with?(".private.swiftinterface", ".package.swiftinterface")
      next if require_interface && !path.end_with?(".swiftinterface")

      if path.end_with?(".swiftinterface") && (leak = File.read(path)[private_module])
        abort "UndoKit's public Swift interface mentions #{leak}: #{path}"
      end
      FileUtils.cp(path, isolated_module)
    end
    if require_interface && Dir.glob(File.join(isolated_module, "*.swiftinterface")).empty?
      abort "UndoKit's public Swift interfaces are missing from #{products}"
    end
    products = directory
  end

  compiler += [search_flag, products]
  control = File.join(directory, "PublicClient.swift")
  File.write(control, "import UndoKit\ntypealias PublicHistory = HistorySnapshot\n")
  output, status = Open3.capture2e(*compiler, control)
  abort "Independent client could not import UndoKit:\n#{output}" unless status.success?

  store_probe = ["@MainActor func forbiddenDatabase(in store: HistoryStore) { _ = store.database }",
                 /\A(?:value of type 'HistoryStore' has no member 'database'|'database' is inaccessible due to '\w+' protection level)\z/]
  verify_hidden!(compiler, directory, "UndoKitClient.swift", "UndoKit", type_probes + [store_probe])
  directly_visible = verify_hidden!(direct_compiler, directory, "PersistenceClient.swift",
                                    "UndoKitPersistence", type_probes.first(private_types.size), allow_missing_module: true)

  output, status = Open3.capture2e(
    "xcrun", "swift-symbolgraph-extract", "-module-name", "UndoKit", "-target", target,
    "-sdk", sdk.strip, search_flag, products, "-minimum-access-level", "public", "-skip-synthesized-members",
    "-module-cache-path", module_cache, "-output-dir", directory)
  abort output unless status.success?

  graphs = Dir.glob(File.join(directory, "UndoKit*.symbols.json")).map do |graph|
    JSON.parse(File.read(graph))
  end
  symbols = graphs.flat_map { |graph| graph.fetch("symbols") }
  abort "UndoKit public symbol graph is empty" if symbols.empty?
  public_aliases = symbols.map do |symbol|
    next unless symbol.fetch("kind").fetch("identifier") == "swift.typealias"

    name = symbol.fetch("names").fetch("title")
    name if name.match?(/\AHistory(?:FoundationFrameworkSet|CoreDataFrameworkManagedObject|\w+RecordCoreDataPropertiesSet)\z/)
  end.compact
  abort "UndoKit exports generated Core Data aliases: #{public_aliases.uniq.sort.join(', ')}" unless public_aliases.empty?

  persistence_types = private_types + %w[NSManagedObject NSManagedObjectModel NSManagedObjectContext NSPersistentContainer]
  public_persistence = symbols.map do |symbol|
    name = symbol.fetch("names").fetch("title")
    fragments = symbol.fetch("declarationFragments", []).map do |fragment|
      fragment.fetch("spelling") if fragment.fetch("kind") == "typeIdentifier"
    end.compact
    name if persistence_types.include?(name) || (fragments & persistence_types).any?
  end.compact
  abort "UndoKit exports persistence declarations: #{public_persistence.uniq.sort.join(', ')}" unless public_persistence.empty?

  if check_inventory || write_inventory
    inventory = PublicAPIInventory.render(graphs)
    File.write(write_inventory, inventory) if write_inventory
    if check_inventory
      PublicAPIInventory.check!(check_inventory, inventory)
      puts "UndoKit public API matches #{check_inventory}."
    end
  end

  direct_result = directly_visible ? "denies access to persistence types" : "is unavailable"
  puts "UndoKit public symbols and clients hide persistence. Direct import of UndoKitPersistence #{direct_result}."
end
