# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'fileutils'
require 'json'
require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'shellwords'
require 'tmpdir'
require_relative 'test-native-ios-results'

class NativeIOSTest < Minitest::Test
  RUNNER = File.join(__dir__, 'test-native-ios.rb')

  def with_tools
    Dir.mktmpdir('undokit-native-ios-fixture') do |directory|
      bin = File.join(directory, 'bin')
      FileUtils.mkdir_p(bin)
      tool = <<~'RUBY'
        require 'fileutils'
        require 'json'
        fixture = JSON.parse(ENV.fetch('NATIVE_IOS_FIXTURE'))
        command = ARGV.shift
        File.open(ENV.fetch('NATIVE_IOS_CALLS'), 'a') do |calls|
          calls.puts JSON.generate([command, *ARGV])
        end
        arguments = [command, *ARGV]
        if arguments.take(2) == %w[xcrun simctl] || arguments.take(2) == %w[xcodebuild test]
          File.open(File.join(ENV.fetch('UNDOKIT_DERIVED_DATA'), 'simulator.lock'), 'r+') do |lock|
            abort 'The shared simulator lock was free' if lock.flock(File::LOCK_EX | File::LOCK_NB)
          end
        end
        case arguments
        when %w[xcodebuild -version]
          puts "Xcode 27.2\nBuild version 27B52"
        when %w[xcrun swift --version]
          puts 'Apple Swift version 6.4.2 (swiftlang-6.4.2.1.9 clang-2100.4.1.1)'
        when %w[xcrun simctl runtime match list -j]
          puts JSON.generate(fixture.fetch('matches'))
        when %w[xcrun simctl list -j]
          puts JSON.generate(fixture.fetch('inventory'))
        else
          case arguments.take(3)
          when %w[xcrun simctl create]
            abort 'Wrong runtime selected' unless ARGV.last == 'com.apple.CoreSimulator.SimRuntime.iOS-27-2'
            puts '72CD73C9-9EBB-4FEA-BB5A-B011689CB7E6'
          when %w[xcrun simctl boot], %w[xcrun simctl bootstatus],
               %w[xcrun simctl shutdown], %w[xcrun simctl delete]
            abort 'Mutated a pre-existing simulator' unless ARGV.fetch(2) == '72CD73C9-9EBB-4FEA-BB5A-B011689CB7E6'
            abort 'Boot did not finish' if fixture['bootFailure'] && ARGV.fetch(1) == 'bootstatus'
          when %w[xcodebuild test -quiet]
            abort 'Wrong Xcode scheme' unless ARGV.fetch(ARGV.index('-scheme') + 1) == 'UndoKit'
            abort 'Wrong Xcode configuration' unless ARGV.fetch(ARGV.index('-configuration') + 1) == 'Debug'
            unless ARGV.fetch(ARGV.index('-destination') + 1) == 'platform=iOS Simulator,id=72CD73C9-9EBB-4FEA-BB5A-B011689CB7E6'
              abort 'Wrong Xcode destination'
            end
            result = ARGV.fetch(ARGV.index('-resultBundlePath') + 1)
            Dir.mkdir(result)
            File.write(File.join(result, 'start'), Time.now.to_f)
            exit fixture.fetch('buildStatus', 0)
          when %w[xcrun xcresulttool get]
            result = ARGV.fetch(ARGV.index('--path') + 1)
            start = Float(File.read(File.join(result, 'start')))
            if ARGV.fetch(3) == 'summary'
              start -= 3600 if fixture['stale']
              puts JSON.generate('startTime' => start, 'finishTime' => start + 0.05, 'result' => 'Passed',
                                 'totalTestCount' => 3, 'failedTests' => 0)
            else
              abort 'Invalid result bundle' if fixture['unreadable']
              puts JSON.generate(fixture.fetch('tree'))
            end
          else
            abort "Unexpected call #{arguments.inspect}"
          end
        end
      RUBY
      tool_path = File.join(directory, 'tool.rb')
      File.write(tool_path, tool)
      %w[xcodebuild xcrun].each do |name|
        path = File.join(bin, name)
        delegate = if name == 'xcrun'
          "case \"$*\" in simctl*|xcresulttool*|'swift --version') ;; *) exec /usr/bin/xcrun \"$@\" ;; esac\n"
        end
        command = Shellwords.join([RbConfig.ruby, tool_path, name])
        File.write(path, "#!/bin/sh\n#{delegate}exec #{command} \"$@\"\n")
        File.chmod(0o700, path)
      end
      @env = {
        'PATH' => "#{bin}#{File::PATH_SEPARATOR}#{ENV.fetch('PATH')}",
        'UNDOKIT_DERIVED_DATA' => File.join(directory, 'build'),
        'NATIVE_IOS_CALLS' => File.join(directory, 'calls.jsonl')
      }
      @output = File.join(directory, 'evidence')
      yield
    end
  end

  def run_fixture(fixture)
    Open3.capture2e(@env.merge('NATIVE_IOS_FIXTURE' => JSON.generate(fixture)),
                    RbConfig.ruby, RUNNER, '--output', @output)
  end

  def test_rejects_an_installed_runtime_that_does_not_match_the_sdk
    with_tools do
      fixture = passing_fixture
      fixture.fetch('inventory').fetch('runtimes').shift
      output, status = run_fixture(fixture)
      refute status.success?, output
      assert_match(/Install the matched iOS Simulator runtime.*24B8117/, output)
    end
  end

  def test_records_all_bundles_and_the_uikit_suite_then_retires_its_device
    with_tools do
      output, status = run_fixture(passing_fixture)
      assert status.success?, output
      report = JSON.parse(File.read(File.join(@output, 'report.json')))
      assert_equal required_bundles.sort, report.fetch('bundles').keys.sort
      assert_equal({ 'passed' => 1, 'skipped' => 1, 'failed' => 0, 'expectedFailures' => 0, 'total' => 2 },
                   report.fetch('bundles').fetch('UndoKitTests'))
      assert_equal 1, report.fetch('bundles').fetch('UndoKitPersistenceTests').fetch('passed')
      assert_equal 1, report.fetch('uikitBinding').fetch('passed')
      assert_equal '24B8117', report.fetch('destination').fetch('runtimeBuild')
      assert_equal 'Passed', report.fetch('result')
      assert_operator report.fetch('durationSeconds'), :>, 0
      assert_retired_device
    end
  end

  def test_rejects_results_from_an_earlier_run
    assert_rejected(passing_fixture.merge('stale' => true), /Stale or incomplete XCTest timing/)
  end

  def test_preserves_a_preexisting_result_directory
    with_tools do
      result = File.join(@output, 'UndoKit.xcresult')
      FileUtils.mkdir_p(result)
      marker = File.join(result, 'prior')
      File.write(marker, 'prior evidence')
      output, status = run_fixture(passing_fixture)
      refute status.success?, output
      assert_match(/Use a fresh output directory/, output)
      assert_equal 'prior evidence', File.read(marker)
      refute File.exist?(@env.fetch('NATIVE_IOS_CALLS'))
    end
  end

  def test_rejects_an_absent_persistence_bundle
    fixture = passing_fixture
    bundles(fixture).delete(persistence_bundle(fixture))
    assert_rejected(fixture, /No XCTest bundle named UndoKitPersistenceTests/)
  end

  def test_rejects_an_empty_persistence_bundle
    fixture = passing_fixture
    persistence_bundle(fixture).fetch('children').clear
    assert_rejected(fixture, /No XCTest cases in UndoKitPersistenceTests/)
  end

  def test_new_private_test_bundles_must_contribute_passing_tests
    with_tools do
      source = File.dirname(@output)
      FileUtils.mkdir_p(File.join(source, 'scripts/modules'))
      File.write(File.join(source, 'scripts/modules/policy.json'), JSON.generate('Private' => {}, 'PrivateTests' => {}))
      fixture = passing_fixture
      bundles(fixture) << { 'nodeType' => 'Unit test bundle', 'name' => 'PrivateTests',
                            'children' => [{ 'nodeType' => 'Test Case', 'result' => 'Skipped' }] }
      result = File.join(source, 'Mac.xcresult')
      Dir.mkdir(result)
      File.write(File.join(result, 'start'), Time.now.to_f)
      probe = <<~'RUBY'
        result, source = ARGV
        errors = UndoKitNativeTestResults.verify(result, source, {}, source: source)
        abort errors.join("\n") unless errors.empty?
      RUBY
      output, status = Open3.capture2e(@env.merge('NATIVE_IOS_FIXTURE' => JSON.generate(fixture)),
                                      RbConfig.ruby, '-r', File.join(__dir__, 'test-native-ios-results'),
                                      '-e', probe, result, source)
      refute status.success?, output
      assert_match(/No passing tests in PrivateTests/, output)
    end
  end

  def test_rejects_an_all_skipped_persistence_bundle
    fixture = passing_fixture
    persistence_bundle(fixture).fetch('children').first['result'] = 'Skipped'
    assert_rejected(fixture, /No passing tests in UndoKitPersistenceTests/)
  end

  def test_rejects_failed_tests_even_when_xcodebuild_exits_successfully
    fixture = passing_fixture
    persistence_bundle(fixture).fetch('children') << {
      'nodeType' => 'Test Case', 'name' => 'testRecovery()', 'result' => 'Failed'
    }
    assert_rejected(fixture, /Failed XCTest cases in UndoKitPersistenceTests/)
  end

  def test_rejects_an_unreadable_result
    assert_rejected(passing_fixture.merge('unreadable' => true), /Unreadable XCTest tests.*Invalid result bundle/)
  end

  def test_rejects_a_failed_build_with_readable_results
    assert_rejected(passing_fixture.merge('buildStatus' => 65), /xcodebuild failed with status 65/)
  end

  def test_deletes_the_temporary_device_when_boot_does_not_finish
    assert_rejected(passing_fixture.merge('bootFailure' => true), /simctl bootstatus .* failed/)
  end

  def test_rejects_results_for_a_different_device
    fixture = passing_fixture
    fixture.fetch('tree').fetch('devices').first['deviceId'] = 'EXISTING-BOOTED'
    assert_rejected(fixture, /XCTest ran on a different simulator or runtime/)
  end

  def test_rejects_framework_results_without_uikit_binding_coverage
    fixture = passing_fixture
    framework = bundles(fixture).find { |node| node['name'] == 'UndoKitTests' }
    suite = framework.fetch('children').find { |node| node['name'] == 'HistoryUIKitBindingTests' }
    suite['name'] = 'HistoryBindingTests'
    assert_rejected(fixture, /No passing tests in HistoryUIKitBindingTests/)
  end

  def assert_rejected(fixture, error)
    with_tools do
      output, status = run_fixture(fixture)
      refute status.success?, output
      assert_match(error, output)
      assert_retired_device
    end
  end

  def assert_retired_device
    calls = File.readlines(@env.fetch('NATIVE_IOS_CALLS')).map { |line| JSON.parse(line) }
    assert_equal [%w[xcrun simctl shutdown 72CD73C9-9EBB-4FEA-BB5A-B011689CB7E6],
                  %w[xcrun simctl delete 72CD73C9-9EBB-4FEA-BB5A-B011689CB7E6]], calls.last(2)
  end

  def bundles(fixture)
    fixture.fetch('tree').fetch('testNodes').first.fetch('children')
  end

  def persistence_bundle(fixture)
    bundles(fixture).find { |node| node['name'] == 'UndoKitPersistenceTests' }
  end

  def required_bundles
    UndoKitNativeTestResults.required_bundles(File.expand_path('..', __dir__))
  end

  def passing_fixture
    runtime = 'com.apple.CoreSimulator.SimRuntime.iOS-27-2'
    passed = { 'nodeType' => 'Test Case', 'name' => 'testEditing()', 'result' => 'Passed' }
    skipped = { 'nodeType' => 'Test Case', 'name' => 'testMacProcess()', 'result' => 'Skipped' }
    {
      'matches' => {
        'iphoneos27.2' => {
          'platform' => 'com.apple.platform.iphoneos',
          'chosenRuntimeBuild' => '24B8117', 'defaultBuild' => '24B8118', 'sdkVersion' => '27.2'
        }
      },
      'inventory' => {
        'runtimes' => [
          {
            'identifier' => runtime, 'isAvailable' => true, 'version' => '27.2', 'buildversion' => '24B8117',
            'supportedDeviceTypes' => [{ 'name' => 'iPhone 17', 'identifier' => 'com.apple.CoreSimulator.SimDeviceType.iPhone-17' }]
          },
          {
            'identifier' => 'com.apple.CoreSimulator.SimRuntime.iOS-27-1',
            'isAvailable' => true, 'version' => '27.1', 'buildversion' => '24A123'
          }
        ],
        'devices' => {
          runtime => [
            { 'udid' => 'EXISTING-BOOTED', 'isAvailable' => true, 'state' => 'Booted' },
            { 'udid' => 'EXISTING-SHUTDOWN', 'isAvailable' => true, 'state' => 'Shutdown' }
          ]
        }
      },
      'tree' => {
        'devices' => [
          { 'deviceId' => '72CD73C9-9EBB-4FEA-BB5A-B011689CB7E6', 'osVersion' => '27.2', 'osBuildNumber' => '24B8117' }
        ],
        'testNodes' => [
          { 'nodeType' => 'Test Plan', 'name' => 'UndoKit', 'children' => [
            { 'nodeType' => 'Unit test bundle', 'name' => 'UndoKitTests', 'children' => [
              { 'nodeType' => 'Test Suite', 'name' => 'HistoryUIKitBindingTests', 'children' => [passed] },
              skipped
            ] },
            *required_bundles.drop(1).map do |name|
              { 'nodeType' => 'Unit test bundle', 'name' => name, 'children' => [passed.dup] }
            end
          ] }
        ]
      }
    }
  end
end
