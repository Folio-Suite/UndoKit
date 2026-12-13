# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'json'
require 'open3'
require 'securerandom'
require_relative 'build-support'

module UndoKitSimulator
  def self.simctl(*arguments)
    output, status = Open3.capture2('xcrun', 'simctl', *arguments)
    raise "simctl #{arguments.join(' ')} failed" unless status.success?
    output
  end

  # Each runner restores its own boot state. Serialize those runs across checkouts.
  def self.standard(interactive: false, strict: false, isolated: false)
    @lock ||= File.open(File.join(UndoKitBuild.directory, 'simulator.lock'), File::RDWR | File::CREAT, 0o600)
    @lock.flock(File::LOCK_EX)
    matches = JSON.parse(simctl('runtime', 'match', 'list', '-j'))
    match = matches.values.find { |sdk| sdk['platform'] == 'com.apple.platform.iphoneos' }
    inventory = JSON.parse(simctl('list', '-j'))
    runtimes = inventory.fetch('runtimes').select do |entry|
      entry['isAvailable'] && entry.fetch('identifier').start_with?('com.apple.CoreSimulator.SimRuntime.iOS-')
    end
    preferred_build = match && (match['chosenRuntimeBuild'] || match['defaultBuild'])
    runtime = runtimes.find { |entry| entry['buildversion'] == preferred_build } if preferred_build
    if strict && !runtime
      expected = preferred_build ? "build #{preferred_build}" : 'no runtime build matched the selected SDK'
      raise "Install the matched iOS Simulator runtime in Xcode Settings (#{expected})"
    end
    runtime ||= runtimes.first
    raise 'Install the iOS Simulator runtime in Xcode Settings to run this check' unless runtime

    id = runtime.fetch('identifier')
    runtime_details = {
      'runtimeIdentifier' => id, 'runtimeVersion' => runtime.fetch('version'), 'runtimeBuild' => runtime.fetch('buildversion')
    }
    devices = inventory.fetch('devices').fetch(id, []).select { |device| device['isAvailable'] }
    unless isolated
      selected = devices.find { |device| device['state'] == 'Booted' } ||
                 devices.find { |device| device['state'] == 'Shutdown' }
    end
    unless selected
      type = runtime.fetch('supportedDeviceTypes').first
      raise "CoreSimulator lists no supported device for #{runtime['name']}" unless type
      name = "UndoKit #{type.fetch('name')} #{SecureRandom.hex(3)}"
      udid = simctl('create', name, type.fetch('identifier'), id).strip
      @temporary = udid unless interactive || isolated
      selected = {'udid' => udid, 'name' => name, 'state' => 'Shutdown'}
    end
    selected.merge(runtime_details)
  end

  # Registered before each runner's cleanup, which may still need the app's container.
  at_exit { system('xcrun', 'simctl', 'delete', @temporary) if @temporary }
end
