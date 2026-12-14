# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'json'

class UndoKitSimulatorLifecycle
  def initialize(simulator, command:, logger: ->(line) { puts line })
    @simulator = simulator
    @command = command
    @logger = logger
    @retried_shutdown = false
  end

  def install(app)
    trace('install started')
    output, status = @command.call('install', @simulator.fetch('udid'), app)
    return output if status.success?

    state = trace('install failure')
    if @retried_shutdown || !shutdown_error?(output) || state != 'Shutdown'
      raise "simctl install failed (#{status.exitstatus}): #{safe_output(output, app)}"
    end

    @retried_shutdown = true
    checked!('boot', @simulator.fetch('udid'))
    trace('boot started after shutdown')
    checked!('bootstatus', @simulator.fetch('udid'), '-b')
    trace('boot completed; attempting one install retry')
    retry_output, retry_status = @command.call('install', @simulator.fetch('udid'), app)
    return retry_output if retry_status.success?

    raise "simctl install retry failed (#{retry_status.exitstatus}): #{safe_output(retry_output, app)}"
  end

  def trace(event)
    state = device_state || 'unknown'
    @logger.call("Simulator lifecycle: #{event}; runtime=#{@simulator['runtimeIdentifier']} #{@simulator['runtimeVersion']}; state=#{state}")
    state
  end

  private

  def shutdown_error?(output)
    output.include?('(domain=com.apple.CoreSimulator.SimError, code=405)') &&
      output.include?('Unable to lookup in current state: Shutdown')
  end

  def safe_output(output, app = nil)
    text = app ? output.gsub(app, '<consumer-app>') : output
    text.gsub(@simulator.fetch('udid'), '<device>')
      .gsub(%r{/(?:Users|private|var|tmp)/[^\s'"<>]+}, '<local-path>')
  end

  def device_state
    output, status = @command.call('list', 'devices', '--json')
    return false unless status.success?

    devices = JSON.parse(output).fetch('devices').fetch(@simulator.fetch('runtimeIdentifier'), [])
    selected = devices.find { |device| device['udid'] == @simulator.fetch('udid') }
    selected && selected['state']
  rescue JSON::ParserError, KeyError, TypeError, NoMethodError
    nil
  end

  def checked!(*arguments)
    output, status = @command.call(*arguments)
    return output if status.success?

    raise "simctl #{arguments.first} failed (#{status.exitstatus}): #{safe_output(output)}"
  end
end
