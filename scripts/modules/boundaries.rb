# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'json'
require 'open3'
require 'optparse'
require 'tmpdir'
require 'yaml'
require_relative '../scale/source-inventory'
require_relative 'xcode-graph'

module ModuleBoundaries
  class Error < StandardError; end

  class Check
    BASE_TARGETS = %w[UndoKit UndoKitPersistence UndoKitTests UndoKitPersistenceTests].freeze
    PACKAGE_ONLY = %w[ScaleProbe ScaleWorkload].freeze

    attr_reader :errors

    def initialize(root, temporary)
      @root = root
      @temporary = temporary
      @environment = { 'CLANG_MODULE_CACHE_PATH' => ENV.fetch('CLANG_MODULE_CACHE_PATH', File.join(temporary, 'ModuleCache')) }
      @errors = []
    end

    def run
      policy = JSON.parse(File.read(File.join(@root, 'scripts/modules/policy.json')))
      libraries = policy.keys.reject { |name| name.end_with?('Tests') }
      missing = (BASE_TARGETS | libraries.map { |name| "#{name}Tests" }) - policy.keys
      raise Error, "Missing required module policies: #{missing.join(', ')}" unless missing.empty?

      manifest = package('dump-package')
      package_targets = manifest.fetch('targets').to_h { |target| [target.fetch('name'), target] }
      described_targets = package('describe', '--type', 'json').fetch('targets').to_h { |target| [target.fetch('name'), target] }
      graph = JSON.parse(command('plutil', '-convert', 'json', '-o', '-', File.join(XcodeGraph::PROJECT, 'project.pbxproj')))
      xcode = XcodeGraph.new(@root, graph)

      check_targets('SwiftPM', package_targets.keys - PACKAGE_ONLY, policy.keys)
      check_targets('Xcode', xcode.targets.keys, policy.keys)
      product = manifest.fetch('products').map { |entry| entry.values_at('name', 'type', 'targets') }
      unless product == [['UndoKit', { 'library' => ['dynamic'] }, ['UndoKit']]]
        errors << 'SwiftPM must export the single dynamic UndoKit library containing only the UndoKit target'
      end

      scale = ScaleSourceInventory.hashes(@root, [])
      lint = YAML.safe_load(File.read(File.join(@root, '.swiftlint.yml')))
      source_sets = {}
      policy.each do |name, rules|
        package_target = package_targets[name]
        native_target = xcode.targets[name]
        next unless package_target && native_target

        check_role(name, package_target, native_target, xcode)
        check_dependencies(name, rules.fetch('dependencies'), package_target, native_target)
        target = described_targets.fetch(name)
        swift_sources = target.fetch('sources').select { |path| File.extname(path) == '.swift' }
                              .map { |path| File.join(target.fetch('path'), path) }
        native_sources = native_target.fetch(:sources)
        compare("SwiftPM #{name} source membership", swift_sources, native_sources, 'source')
        files = Dir.glob(File.join(@root, target.fetch('path'), '**/*.swift'))
                   .map { |path| path.delete_prefix(@root + '/') }.sort
        compare("SwiftPM #{name} files on disk", swift_sources, files, 'source')
        errors << "#{name} has no Swift source files in either build graph" if files.empty?
        check_inventory(name, files, lint, scale)
        source_sets[name] = files
      end
      check_imports(source_sets, policy) if errors.empty?
    end

    private

    def command(*arguments)
      output, stderr, status = Open3.capture3(@environment, *arguments, chdir: @root)
      raise Error, "#{arguments.first} #{arguments[1]} failed:\n#{stderr}#{output}" unless status.success?

      output
    end

    def package(*arguments)
      JSON.parse(command('xcrun', 'swift', 'package', '--scratch-path', File.join(@temporary, 'Package'), *arguments))
    end

    def check_targets(graph, actual, expected)
      compare("#{graph} target membership", actual, expected, 'target')
    end

    def compare(label, actual, expected, entry)
      (actual - expected).sort.each { |name| errors << "#{label}: unexpected #{entry} #{name}" }
      (expected - actual).sort.each { |name| errors << "#{label}: missing #{entry} #{name}" }
    end

    def check_role(name, package_target, native_target, xcode)
      test = name.end_with?('Tests')
      package_role = test ? 'test' : 'regular'
      native_role = test ? 'test' : (name == 'UndoKit' ? 'framework' : 'static library')
      unless package_target.fetch('type') == package_role && native_target.fetch(:type) == native_role
        errors << "#{name} must be a SwiftPM #{package_role} target and Xcode #{native_role}"
      end
      errors << "Xcode shared scheme does not run #{name}" if test && !xcode.testable?(native_target, name)
      errors << 'Xcode shared scheme does not build UndoKit' if name == 'UndoKit' && !xcode.builds_framework?(native_target)
    end

    def check_dependencies(name, expected, package_target, native_target)
      dependencies = package_target.fetch('dependencies').map do |dependency|
        if dependency.key?('byName') || dependency.key?('target')
          target, *conditions = dependency['byName'] || dependency.fetch('target')
          errors << "SwiftPM #{name} has a conditional dependency #{target}" if conditions.compact.any?
          target
        else
          errors << "SwiftPM #{name} has an undeclared dependency #{dependency.inspect}"
          nil
        end
      end.compact
      compare("SwiftPM #{name}", dependencies, expected, 'dependency')
      native_expected = expected - PACKAGE_ONLY
      compare("Xcode #{name}", native_target.fetch(:dependencies), native_expected, 'dependency')
      compare("Xcode #{name} link phase", native_target.fetch(:links), native_expected, 'library')
    end

    def check_inventory(name, files, lint, scale)
      includes = lint.fetch('included', [])
      excludes = lint.fetch('excluded', [])
      files.each do |path|
        included = includes.empty? || matches_lint_paths?(path, includes)
        errors << "SwiftLint omits #{name} source #{path}" unless included && !matches_lint_paths?(path, excludes)
        next if name.end_with?('Tests')

        errors << "Scale source accounting omits #{name} source #{path}" unless scale.key?(path)
      end
    end

    def matches_lint_paths?(file, paths)
      parents = Pathname.new(file).ascend.map(&:to_s)
      paths.any? do |path|
        normalized = Pathname.new(path).cleanpath.to_s
        parents.any? { |parent| File.fnmatch?(normalized, parent, File::FNM_PATHNAME | File::FNM_EXTGLOB) }
      end
    end

    def check_imports(source_sets, policy)
      paths = source_sets.values.flatten.uniq.sort
      swiftc = command('xcrun', '--find', 'swiftc').strip
      sdk = command('xcrun', '--sdk', 'macosx', '--show-sdk-path').strip
      host = File.expand_path('../lib/swift/host', File.dirname(swiftc))
      parser = File.join(@temporary, 'swift-imports')
      command(swiftc, '-sdk', sdk, '-I', host, '-L', host, '-Xlinker', '-rpath', '-Xlinker', host,
              File.join(__dir__, 'swift-imports.swift'), '-o', parser)
      imports = JSON.parse(command(parser, *paths))
      source_sets.each do |name, files|
        rules = policy.fetch(name)
        allowed = rules.fetch('imports')
        files.each do |file|
          imports.fetch(file).each do |entry|
            imported = entry.fetch('module')
            local_target = policy.key?(imported) || PACKAGE_ONLY.include?(imported)
            next if allowed.include?(imported) && (!local_target || rules.fetch('dependencies').include?(imported))

            errors << "#{file}:#{entry.fetch('line')}: #{name} may not import #{imported}"
          end
        end
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  root = File.expand_path('../..', __dir__)
  parser = OptionParser.new do |options|
    options.banner = 'Usage: ruby scripts/modules/boundaries.rb [--root PATH]'
    options.on('--root PATH', 'Repository root') { |path| root = File.expand_path(path) }
  end
  begin
    parser.parse!
    raise OptionParser::InvalidArgument, ARGV.join(' ') unless ARGV.empty?

    Dir.mktmpdir('undokit-module-boundaries-') do |temporary|
      check = ModuleBoundaries::Check.new(root, temporary)
      check.run
      unless check.errors.empty?
        abort "Module boundary check failed:\n#{check.errors.join("\n")}"
      end
    end
    puts 'Module boundaries passed for SwiftPM and Xcode.'
  rescue ModuleBoundaries::Error, KeyError, JSON::ParserError, REXML::ParseException, Psych::Exception,
         SystemCallError, OptionParser::ParseError => error
    abort "Module boundary check failed: #{error.message}"
  end
end
