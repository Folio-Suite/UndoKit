# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'fileutils'
require 'json'
require 'optparse'
require 'rbconfig'
require 'time'
require_relative 'standard-simulator'
require_relative 'test-native-ios-results'

root = File.expand_path('..', __dir__)
output = nil
parser = OptionParser.new do |options|
  options.banner = 'Usage: ruby scripts/test-native-ios.rb --output NEW_DIRECTORY'
  options.on('--output DIRECTORY') { |value| output = File.expand_path(value) }
end

begin
  parser.parse!
  abort parser.to_s unless output && ARGV.empty?
  FileUtils.mkdir_p(File.dirname(output))
  begin
    Dir.mkdir(output, 0o700)
  rescue Errno::EEXIST
    abort "Use a fresh output directory for native iOS tests: #{output}"
  end
  puts "Native iOS evidence directory: #{output}"
  report = { 'configuration' => 'Debug' }
  timer = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  raise 'Native iOS tests require the pinned toolchain' unless system(RbConfig.ruby, File.join(__dir__, 'check-toolchain.rb'))

  pinfile = File.join(root, 'UndoKit.xcodeproj', 'project.xcworkspace', 'xcshareddata', 'swiftpm', 'Package.resolved')
  plugin = JSON.parse(File.read(pinfile)).fetch('pins').find { |pin| pin.fetch('identity') == 'swiftlintplugins' }
  unless plugin && plugin.fetch('location') == 'https://github.com/SimplyDanny/SwiftLintPlugins' &&
         plugin.fetch('state').fetch('revision') == 'ef7d692fc6706e8f5628e26bcafaefa445c58a97'
    raise 'Review SwiftLint plugin trust after changing its dependency pin'
  end

  selected = UndoKitSimulator.standard(strict: true, isolated: true)
  report['destination'] = selected
  udid = selected.fetch('udid')
  UndoKitSimulator.simctl('boot', udid)
  booted = true
  UndoKitSimulator.simctl('bootstatus', udid, '-b')

  result = File.join(output, 'UndoKit.xcresult')
  derived_data = UndoKitBuild.directory('NativeiOS')
  started_at = Time.now.to_f
  report['startedAt'] = Time.at(started_at).utc.iso8601(6)
  File.open(File.join(output, 'xcodebuild.log'), 'w') do |log|
    system('xcodebuild', 'test', '-quiet', '-project', File.join(root, 'UndoKit.xcodeproj'),
           '-scheme', 'UndoKit', '-configuration', 'Debug', '-destination', "platform=iOS Simulator,id=#{udid}",
           '-derivedDataPath', derived_data, '-resultBundlePath', result, '-parallel-testing-enabled', 'NO',
           '-disableAutomaticPackageResolution', '-skipPackagePluginValidation', chdir: root, out: log, err: [:child, :out])
    report['xcodebuildExitStatus'] = $?.exitstatus
  end
  errors = UndoKitNativeTestResults.verify(result, output, report, started_at: started_at, destination: selected)
  errors << "xcodebuild failed with status #{report['xcodebuildExitStatus'].inspect}" unless report['xcodebuildExitStatus'] == 0
rescue StandardError => error
  abort error.message unless report

  errors = [error.message]
ensure
  if report
    errors ||= []
    if selected
      cleanup = booted ? %w[shutdown delete] : %w[delete]
      cleanup.each do |command|
        UndoKitSimulator.simctl(command, udid)
      rescue StandardError => error
        errors << "Simulator cleanup: #{error.message}"
      end
    end
    report['durationSeconds'] = Process.clock_gettime(Process::CLOCK_MONOTONIC) - timer
    report['errors'] = errors
    File.write(File.join(output, 'report.json'), JSON.pretty_generate(report) + "\n")
    puts JSON.pretty_generate(report)
    abort errors.join("\n") unless errors.empty?
  end
end
