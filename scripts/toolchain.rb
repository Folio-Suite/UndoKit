# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'json'
require 'open3'

module UndoKitToolchain
  module_function

  VERSION = /\d+(?:\.\d+){1,2}/
  BUILD = /\d{2}[A-Z]\d{1,5}[a-z]?/
  SWIFT = /Apple Swift version #{VERSION} \(swiftlang-\d+(?:\.\d+)+ clang-\d+(?:\.\d+)+\)/

  # Compare the compiler, independent of the host target and driver banner.
  # Keep the original output in provenance, including standalone clang.
  def identity!(xcode, swift)
    build = /\AXcode (#{VERSION})\nBuild version (#{BUILD})\z/.match(xcode.to_s.strip)
    raise ArgumentError, 'Expected production Xcode version and build' unless build
    compiler = /\A(?:swift-driver version: [\d.]+ )?(#{SWIFT})(?:\nTarget: [\w.-]+)?\z/.match(swift.to_s.strip)
    raise ArgumentError, 'Expected Apple Swift 6 or later with compiler and clang builds' unless compiler && compiler[1][/\d+/].to_i >= 6
    [build[1], build[2], compiler[1]]
  end

  def documentation!(toolchain)
    clang = toolchain.fetch('clang').to_s
    unless clang.match?(/\AApple clang version \d+(?:\.\d+)+ \(clang-\d+(?:\.\d+)+\)$/)
      raise ArgumentError, 'Expected standalone Apple clang version and build'
    end
    identity!(toolchain.fetch('xcode'), toolchain.fetch('swift'))
  end

  def preview?(app)
    File.basename(app).match?(/beta|preview|candidate|rc/i)
  end

  def current!
    selected = ENV['DEVELOPER_DIR'] || Open3.capture2('xcode-select', '-p').first.strip
    app = selected.split('/Contents/Developer').first
    if app && (preview?(app) || (File.directory?(app) && preview?(File.realpath(app))))
      raise ArgumentError, 'Select production Xcode instead of a preview'
    end
    outputs = [%w[xcodebuild -version], %w[xcrun swift --version]].map do |command|
      output, status = Open3.capture2e(*command)
      puts output
      raise ArgumentError, "Failed to run #{command.join(' ')}" unless status.success?
      output
    end
    identity!(*outputs)
  end

  def check_selected!(version, build, latest, hosted: false)
    return unless latest
    installed, expected, directory = latest
    order = version.split('.').map(&:to_i) <=> installed
    return if (order > 0 && !hosted) || (order == 0 && build == expected)
    raise ArgumentError, "Select the latest production Xcode (#{installed.join('.')} #{expected}) with DEVELOPER_DIR=#{directory}"
  end

  # Inspect bundle metadata only. Never run other copies of Xcode to rank them.
  def latest_installed(apps = Dir.glob('/Applications/Xcode*.app'))
    apps.map do |app|
      next if !File.directory?(app) || preview?(app) || app.match?(/[\r\n]/)
      next if preview?(File.realpath(app)) || !File.directory?(File.join(app, 'Contents/Developer'))
      plist = File.join(app, 'Contents/version.plist')
      next unless File.file?(plist)
      output, status = Open3.capture2('/usr/bin/plutil', '-convert', 'json', '-o', '-', plist)
      next unless status.success?
      info = JSON.parse(output)
      version = info['CFBundleShortVersionString'].to_s
      build = info['ProductBuildVersion'].to_s
      next unless version.match?(/\A#{VERSION}\z/) && build.match?(/\A#{BUILD}\z/)
      [version.split('.').map(&:to_i), build, File.join(app, 'Contents/Developer')]
    end.compact.max_by { |version, build, _| [version, build.to_i, build[/[A-Z]/], build[/[A-Z](\d+)/, 1].to_i, build] }
  end
end
