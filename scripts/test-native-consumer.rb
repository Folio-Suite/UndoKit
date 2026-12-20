# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'minitest/autorun'
require_relative 'consumer/simulator-lifecycle'

class NativeConsumerSimulatorLifecycleTest < Minitest::Test
  Status = Struct.new(:success?, :exitstatus)
  APP = '/private/tmp/secret/Consumer.app'.freeze
  SHUTDOWN = <<~ERROR.freeze
    An error was encountered processing the command (domain=com.apple.CoreSimulator.SimError, code=405):
    Unable to lookup in current state: Shutdown
  ERROR

  def setup
    @state = 'Booted'
    @commands = []
    @log = []
    @errors = [SHUTDOWN]
    simulator = {'udid' => 'temporary-device', 'runtimeIdentifier' => 'iOS-27-2', 'runtimeVersion' => '27.2'}
    @lifecycle = UndoKitSimulatorLifecycle.new(simulator, command: method(:simctl), logger: @log.method(:push))
  end

  def simctl(command, *args)
    @commands << command
    if command == 'list'
      rows = [{'udid' => 'personal', 'state' => 'Shutdown'}, {'udid' => 'temporary-device', 'state' => @state}]
      return [JSON.generate('devices' => {'iOS-27-2' => rows}), Status.new(true, 0)]
    end
    assert_equal 'temporary-device', args.first
    @state = 'Booting' if command == 'boot'
    return ["cannot delete /private/tmp/secret/device", Status.new(false, 1)] if command == 'delete' && @delete_error
    return ['device not ready', Status.new(false, 1)] if command == 'bootstatus' && @boot_error
    @state = 'Booted' if command == 'bootstatus'
    if command == 'install' && !@errors.empty?
      @state = 'Shutdown' unless @stay_booted
      return [@errors.shift, Status.new(false, 149)]
    end
    ['', Status.new(true, 0)]
  end

  def test_early_boot_defers_readiness_until_install_and_rechecks_each_route
    @state = 'Shutdown'
    @errors.clear
    @lifecycle.start_boot
    assert_equal 'Booting', @state
    refute_includes @commands, 'bootstatus'
    2.times do
      @lifecycle.install(APP)
      assert_equal 'Booted', @state
    end
    assert_equal %w[boot bootstatus install bootstatus install], @commands - ['list']
  end

  def test_shutdown_during_compilation_does_not_spend_the_install_retry
    @state = 'Shutdown'
    @lifecycle.start_boot
    @state = 'Shutdown'
    @lifecycle.install(APP)
    assert_equal %w[boot boot bootstatus install boot bootstatus install], @commands - ['list']
  end

  def test_cleanup_owns_the_booting_device_even_when_the_build_fails
    @state = 'Shutdown'
    @lifecycle.start_boot
    @lifecycle.cleanup
    assert_equal %w[boot shutdown delete], @commands - ['list']
  end

  def test_failed_readiness_stops_the_install
    @boot_error = true
    @lifecycle.start_boot
    error = assert_raises(RuntimeError) { @lifecycle.install(APP) }
    assert_includes error.message, 'simctl bootstatus failed'
    refute_includes @commands, 'install'
  end

  def test_shutdown_during_install_is_recovered_once_on_owned_simulator
    @lifecycle.install(APP)
    assert_equal %w[bootstatus install boot bootstatus install], @commands - ['list']
    assert_match(/runtime=iOS-27-2.*state=Shutdown/, @log.join("\n"))
    assert_match(/runtime=iOS-27-2.*state=Booted/, @log.join("\n"))
    assert_includes @log.join, 'CoreSimulator.SimError 405 (exit 149)'
    refute_includes @log.join, APP
  end

  def test_unrelated_install_failure_is_preserved_without_reboot
    @errors = [SHUTDOWN.sub('com.apple.CoreSimulator.SimError', 'other') + APP]
    error = assert_raises(RuntimeError) { @lifecycle.install(APP) }
    assert_includes error.message, 'domain=other'
    refute_includes error.message, '/private/tmp/secret'
    refute_includes @commands, 'boot'
  end

  def test_another_shutdown_device_does_not_justify_a_retry
    @stay_booted = true
    assert_raises(RuntimeError) { @lifecycle.install(APP) }
    refute_includes @commands, 'boot'
  end

  def test_shutdown_recovery_retries_install_only_once
    @errors << SHUTDOWN
    error = assert_raises(RuntimeError) { @lifecycle.install(APP) }
    assert_includes error.message, 'install retry failed'
    assert_equal 2, @commands.count('install')
    assert_equal 1, @commands.count('boot')
  end

  def test_cleanup_failure_cannot_pass_or_expose_private_device_information
    @delete_error = true
    error = assert_raises(RuntimeError) { @lifecycle.cleanup }
    assert_includes error.message, 'delete failed'
    refute_includes error.message, '/private/tmp/secret'
    assert_equal %w[shutdown delete], @commands.reject { |command| command == 'list' }
  end
end
