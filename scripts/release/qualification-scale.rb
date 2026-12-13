# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

module QualificationScale
  GIB = 1024**3

  module_function

  def mac_complete?(report, candidate, receipt)
    return false unless report['result'] == 'mac_workload_completed' && source_matches?(report, candidate, receipt)

    options = report.fetch('options')
    environment = receipt.fetch('environment')
    runtime = report.fetch('os')
    return false unless options.values_at('groups', 'seed', 'repetitions', 'reopens') == [10_000, 11, 3, 10] &&
                        report['budgetsDeclaredBeforeBuild'] == true && report.fetch('artifactSHA256').key?('ScaleProbe') &&
                        bounded?(options['seconds'], 600) && bounded?(options['rss'], 2 * GIB) && bounded?(options['disk'], 12 * GIB) &&
                        options['free'] == 20 * GIB && report['architecture'] == environment['architecture'] &&
                        runtime[/^ProductVersion:\s*([\d.]+)$/, 1] == environment['osVersion'] &&
                        runtime[/^BuildVersion:\s*(\w+)$/, 1] == environment['osBuild']

    runs_complete?(report.fetch('runs'), 'reopens', 'macOS', environment) do |run|
      run['phase'] == 'completed' && bounded?(run.fetch('elapsedSecondsIncludingReopens'), options.fetch('seconds')) &&
        bounded?(run.fetch('peakCombinedRSSBytes'), options.fetch('rss')) && bounded?(run.fetch('peakFullOwnedAllocatedBytes'), options.fetch('disk'))
    end
  end

  def ios_complete?(report, build, build_sha, candidate, receipt)
    environment = receipt.fetch('environment')
    simulation = environment.fetch('execution') == 'simulator'
    sdk, profile, result, platform = if simulation
      ['iphonesimulator', 'simulator-full', 'simulator_evidence_complete_for_review', 'iOS Simulator']
    else
      ['iphoneos', 'smoke', 'physical_evidence_complete_for_review', 'physical iOS']
    end
    return false unless report['result'] == result && report['buildManifestSHA256'] == build_sha &&
                        build.values_at('sdk', 'profile', 'buildSucceeded') == [sdk, profile, true] &&
                        source_matches?(build, candidate, receipt)

    artifacts = build.fetch('artifactSHA256')
    return false if artifacts.empty?

    resident_limit = simulation ? 2 * GIB : 512 * 1024**2
    runs_complete?(report.fetch('runs'), 'freshProcessSamples', platform, environment) do |run|
      workload = run.fetch('workload')
      samples = run.fetch('freshProcessSamples')
      bounded?(workload.fetch('phases').fetch('total'), 900) &&
        samples.all? { |sample| bounded?(sample.fetch('totalSeconds'), 900) } &&
        ([workload] + samples).all? do |record|
          record['installedArtifactSHA256'] == artifacts && bounded?(record.fetch('peakResidentBytes'), resident_limit) &&
            bounded?(record.fetch('peakOwnedAllocatedBytes'), 2 * GIB)
        end
    end
  end

  def source_matches?(record, candidate, receipt)
    toolchain = receipt.fetch('toolchain')
    record['sourceHead'] == candidate['sourceCommit'] && record['sourceDirtyPaths'] == [] &&
      record['configuration'] == receipt['configuration'] &&
      record.fetch('toolchain').lines.map(&:strip) == ["Xcode #{toolchain.fetch('xcodeVersion')}", "Build version #{toolchain.fetch('xcodeBuild')}"] &&
      record.fetch('swift')[/Apple Swift version ([\d.]+)/, 1] == toolchain.fetch('swiftVersion')
  end

  def runs_complete?(runs, samples_key, platform, environment)
    return false unless runs.map { |run| run['seed'] } == [11, 12, 13]

    runs.all? do |run|
      seed = run.fetch('seed')
      workload = run.fetch('workload')
      samples = run.fetch(samples_key)
      pids = [workload.fetch('processID')] + samples.map { |sample| sample.fetch('processID') }
      runtime = workload.fetch('os').match(/\AVersion ([\d.]+) \(Build (\w+)\)\z/)
      runtime_version = environment.fetch('osVersion').split('.').map(&:to_i)
      workload.values_at('groups', 'seed', 'controlledLimitRefusalVerified') == [10_000, seed, true] &&
        workload['platform'] == platform && runtime &&
        (runtime[1].split('.').map(&:to_i) + [0, 0]).take(3) == (runtime_version + [0, 0]).take(3) &&
        runtime[2] == environment['osBuild'] && bounded?(workload.fetch('maximumOrdinaryHeartbeatGapSeconds'), 1, minimum: 0) &&
        samples.size == 10 && pids.uniq.size == 11 && pids.all? { |pid| pid.is_a?(Integer) && pid.positive? } &&
        samples.all? do |sample|
          sample.values_at('hostValue', 'deliveries', 'members', 'canUndo', 'canRedo') == [seed * 100_000 + 20_000, 10_102, 11_112, true, false]
        end && yield(run)
    end
  end

  def bounded?(value, maximum, minimum: 0.000001)
    value.is_a?(Numeric) && value.between?(minimum, maximum)
  end
end
