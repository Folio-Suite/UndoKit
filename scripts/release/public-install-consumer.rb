# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'digest'
require 'fileutils'
require 'json'
require 'open3'

class PublicInstallConsumer
  class Invalid < StandardError; end

  PRODUCT = 'InstallProbe'.freeze
  FIXTURE = File.expand_path('../consumer/HostFixture.swift', __dir__).freeze
  EXPECTED_EDIT = {
    'platform' => 'macOS', 'hostValue' => 'alpha-beta', 'groupMemberCount' => 2,
    'receiptCount' => 3, 'appliedDeliveries' => 3, 'appliedMembers' => 6,
    'reopenedCanUndo' => true, 'reopenedCanRedo' => false, 'bundledModelLoaded' => true
  }.freeze

  def initialize(root, route, git_environment)
    @root = File.join(root, route)
    @route = route
    @environment = ENV.keys.grep(/\A(?:DYLD_|SWIFT_|SWIFTPM_)/).to_h { |key| [key, nil] }.merge(git_environment)
    @environment.merge!('CLANG_MODULE_CACHE_PATH' => File.join(@root, 'clang-cache'),
                        'SWIFT_MODULE_CACHE_PATH' => File.join(@root, 'module-cache'),
                        'TMPDIR' => File.join(@root, 'tmp'), 'SDKROOT' => '')
    @swift_options = ['--package-path', @root, '--scratch-path', File.join(@root, 'build'),
                      '--cache-path', File.join(@root, 'cache'), '--config-path', File.join(@root, 'config'),
                      '--security-path', File.join(@root, 'security'), '--disable-dependency-cache', '--manifest-cache', 'none']
  end

  def source!(url, version, commit)
    prepare(dependencies: %Q{dependencies: [.package(url: "#{url}", exact: "#{version}")],},
            dependency: %Q{.product(name: "UndoKit", package: "UndoKit")})
    command!('dependency resolution', 'xcrun', 'swift', 'package', *@swift_options, 'resolve')
    pins = JSON.parse(File.read(File.join(@root, 'Package.resolved'))).fetch('pins')
    undo_kit = pins.select { |pin| pin['identity'] == 'undokit' }
    expected = {'location' => url, 'kind' => 'remoteSourceControl',
                'state' => {'version' => version, 'revision' => commit}}
    unless undo_kit.size == 1 && undo_kit.first.slice(*expected.keys) == expected
      raise Invalid, 'source consumer did not resolve the exact signed release commit'
    end

    products = build!('--force-resolved-versions')
    run!(products, File.join(products, 'libUndoKit.dylib'))
  end

  def binary!(bundle, runtime_sha)
    prepare(binary_target: '.binaryTarget(name: "UndoKit", path: "UndoKit.xcframework"),',
            dependency: '"UndoKit"')
    File.rename(bundle, File.join(@root, 'UndoKit.xcframework'))
    products = build!
    runtime = File.join(products, 'UndoKit.framework', 'UndoKit')
    unless File.file?(runtime) && Digest::SHA256.file(runtime).hexdigest == runtime_sha
      raise Invalid, 'binary consumer did not install the signed macOS framework executable'
    end

    run!(products, runtime)
  end

  private

  def prepare(dependency:, dependencies: '', binary_target: '')
    sources = File.join(@root, 'Sources', PRODUCT)
    FileUtils.mkdir_p(sources)
    Dir.mkdir(@environment.fetch('TMPDIR'), 0o700)
    FileUtils.copy_file(FIXTURE, File.join(sources, 'HostFixture.swift'))
    File.write(File.join(@root, 'Package.swift'), <<~SWIFT)
      // swift-tools-version: 6.0
      import PackageDescription

      let package = Package(
          name: "PublicInstall",
          platforms: [.macOS(.v14)],
          #{dependencies}
          targets: [
              #{binary_target}
              .executableTarget(name: "#{PRODUCT}", dependencies: [#{dependency}])
          ]
      )
    SWIFT
  end

  def build!(*options)
    arguments = ['xcrun', 'swift', 'build', *@swift_options, '--configuration', 'release', *options,
                 '-Xlinker', '-rpath', '-Xlinker', '@executable_path']
    command!('build', *arguments)
    products = command!('product lookup', *arguments, '--show-bin-path').strip
    products = File.realpath(products)
    raise Invalid, "#{@route} consumer produced files outside its fresh build" unless products.start_with?(File.join(@root, 'build') + '/')

    products
  end

  def run!(products, runtime)
    report = File.join(@root, 'report.json')
    runtime_environment = @environment.merge('DYLD_PRINT_LIBRARIES' => '1', 'UNDOkit_CONSUMER_REPORT' => report,
                                             'UNDOkit_CONSUMER_ROOT' => File.join(@root, 'history'))
    _, diagnostics, status = Open3.capture3(runtime_environment, File.join(products, PRODUCT), chdir: @root)
    raise Invalid, "#{@route} consumer edit and reopen failed" unless status.success?

    loaded = diagnostics.lines.map { |line| line[/^dyld\[\d+\]: <[^>]+> (.+)$/, 1] }.compact.select do |path|
      path.end_with?('/libUndoKit.dylib') || path.match?(%r{/UndoKit\.framework/(?:Versions/[^/]+/)?UndoKit\z})
    end
    unless loaded.size == 1 && File.realpath(loaded.first) == File.realpath(runtime)
      raise Invalid, "#{@route} consumer did not load exactly one UndoKit runtime from its fresh installation"
    end

    evidence = JSON.parse(File.read(report))
    unless evidence.slice(*EXPECTED_EDIT.keys) == EXPECTED_EDIT
      raise Invalid, "#{@route} consumer did not preserve the expected host value, receipts and undo/redo state"
    end
  end

  def command!(label, *command)
    output, _, status = Open3.capture3(@environment, *command, chdir: @root)
    raise Invalid, "#{@route} consumer #{label} failed" unless status.success?

    output
  end
end
