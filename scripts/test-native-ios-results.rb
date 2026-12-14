# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'json'
require 'open3'

module UndoKitNativeTestResults
  # A reviewed runner on main also verifies 1.0 sources predating the module policy.
  def self.required_bundles(source)
    policy = File.join(source, 'scripts/modules/policy.json')
    baseline = %w[UndoKitTests UndoKitPersistenceTests]
    return baseline unless File.file?(policy)

    baseline | JSON.parse(File.read(policy)).keys.grep(/Tests\z/)
  end

  UIKIT_SUITE = 'HistoryUIKitBindingTests'.freeze
  COUNTS = {
    'Passed' => 'passed', 'Skipped' => 'skipped', 'Failed' => 'failed', 'Expected Failure' => 'expectedFailures'
  }.freeze

  def self.read(result, kind, output)
    json, error, status = Open3.capture3('xcrun', 'xcresulttool', 'get', 'test-results', kind, '--path', result)
    raise "Unreadable XCTest #{kind} in #{result}: #{error.strip}" unless status.success?

    File.write(File.join(output, "#{kind}.json"), json)
    JSON.parse(json)
  rescue JSON::ParserError => error
    raise "Unreadable XCTest #{kind} in #{result}: #{error.message}"
  end

  def self.nodes(roots, type, name = nil)
    roots.flat_map do |node|
      matches = node.fetch('nodeType') == type && (name.nil? || node.fetch('name') == name)
      matches ? [node] : nodes(node.fetch('children', []), type, name)
    end
  end

  def self.totals(nodes)
    cases = self.nodes(nodes, 'Test Case')
    counts = COUNTS.values.to_h { |key| [key, 0] }
    cases.each do |test|
      key = COUNTS[test['result']]
      raise "Unknown XCTest result for #{test.fetch('name')}: #{test['result'].inspect}" unless key

      counts[key] += 1
    end
    counts.merge('total' => cases.size)
  end

  def self.verify(result, output, report, started_at: nil, destination: nil, source: File.expand_path('..', __dir__))
    summary = read(result, 'summary', output)
    tree = read(result, 'tests', output)
    report['result'] = summary.fetch('result')
    errors = []
    if started_at
      started = summary['startTime']
      finished = summary['finishTime']
      # XCTest records run timestamps as Unix seconds, with varying precision.
      unless started.is_a?(Numeric) && finished.is_a?(Numeric) &&
             started >= started_at.floor && finished >= started && finished <= Time.now.to_f.ceil
        errors << 'Stale or incomplete XCTest timing'
      end
    end

    bundles = required_bundles(source).to_h do |name|
      bundle_nodes = nodes(tree.fetch('testNodes'), 'Unit test bundle', name)
      counts = totals(bundle_nodes)
      errors << "No XCTest bundle named #{name}" if bundle_nodes.empty?
      errors << "No XCTest cases in #{name}" if !bundle_nodes.empty? && counts.fetch('total').zero?
      errors << "No passing tests in #{name}" if counts.fetch('total').positive? && counts.fetch('passed').zero?
      errors << "Failed XCTest cases in #{name}" if counts.fetch('failed').positive?
      [name, counts]
    end
    report['bundles'] = bundles

    if destination
      devices = tree.fetch('devices')
      same_simulator = devices.one? && devices.first.fetch('deviceId').casecmp?(destination.fetch('udid')) &&
                       devices.first.fetch('osVersion') == destination.fetch('runtimeVersion') &&
                       devices.first.fetch('osBuildNumber', destination.fetch('runtimeBuild')) == destination.fetch('runtimeBuild')
      errors << 'XCTest ran on a different simulator or runtime' unless same_simulator
      framework = nodes(tree.fetch('testNodes'), 'Unit test bundle', 'UndoKitTests')
      suite = nodes(framework, 'Test Suite', UIKIT_SUITE)
      report['uikitBinding'] = totals(suite)
      errors << "No passing tests in #{UIKIT_SUITE}" if report.fetch('uikitBinding').fetch('passed').zero?
    end

    unless summary.fetch('result') == 'Passed' && summary.fetch('failedTests') == 0
      errors << "XCTest summary reports #{summary.fetch('result')} with #{summary.fetch('failedTests')} failures"
    end
    errors
  rescue KeyError, NoMethodError, TypeError => error
    raise "Unreadable XCTest result in #{result}: #{error.message}"
  end
end

if $PROGRAM_NAME == __FILE__
  abort 'Usage: ruby scripts/test-native-ios-results.rb RESULT_BUNDLE' unless ARGV.size == 1

  result = File.expand_path(ARGV.first)
  report = {}
  begin
    errors = UndoKitNativeTestResults.verify(result, File.dirname(result), report)
    puts JSON.pretty_generate(report)
    abort errors.join("\n") unless errors.empty?
  rescue StandardError => error
    abort error.message
  end
end
