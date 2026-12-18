# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'open3'
require 'fileutils'
require 'rbconfig'
require_relative 'qualification-policy'
require_relative '../build-support'
require_relative '../test-native-ios-results'

class QualificationRunners
  def initialize(source:, candidate:, producer:, output:)
    @source = source
    @candidate = candidate
    @producer = producer
    @output = output
  end

  def run(check_ids)
    FileUtils.mkdir_p(@output, mode: 0700)
    check_ids.map do |id|
      raise ArgumentError, "unknown qualification runner #{id}" unless QualificationPolicy::LOCAL_CHECKS.key?(id)
      execute(id)
    end
  end

  private

  def probe(*args)
    value, status = Open3.capture2e(*args)
    raise Errno::ENOENT, "cannot identify #{args.first}" unless status.success?
    value.strip
  end

  def environment
    {'platform' => 'macOS', 'execution' => 'host', 'architecture' => probe('uname', '-m'),
     'osVersion' => probe('sw_vers', '-productVersion'), 'osBuild' => probe('sw_vers', '-buildVersion')}
  end

  def command_for(id, config)
    case id
    when 'native-ios-debug'
      [RbConfig.ruby, 'scripts/test-native-ios.rb', '--output', File.join(@output, id)]
    when 'native-mac-debug'
      %w[xcodebuild test -quiet -project UndoKit.xcodeproj -scheme UndoKit -configuration Debug] +
        ['-destination', 'platform=macOS', '-derivedDataPath', UndoKitBuild.directory('QualificationMac'),
         '-resultBundlePath', File.join(@output, 'Mac.xcresult'), '-disableAutomaticPackageResolution', 'CODE_SIGNING_ALLOWED=NO']
    when 'docc-examples-debug', 'docc-examples-release'
      [RbConfig.ruby, 'scripts/check-documentation-examples.rb', '--configuration', config]
    when 'candidate-integrity'
      [RbConfig.ruby, File.join(__dir__, 'candidate.rb'), 'verify', '--candidate', @candidate]
    else
      # Scale has separate evidence and resource budgets.
      filter = id == 'mac-interruption' ? %w[--filter HistoryTransactionCrashTests] : %w[--skip HistoryScaleTests]
      ['scripts/test-package.sh', '--configuration', config.downcase, *filter]
    end
  end

  def completed?(id, configuration, log)
    case id
    when 'candidate-integrity'
      log.include?('Verified candidate ')
    when 'docc-examples-debug', 'docc-examples-release'
      log.match?(/^Documentation examples passed \([1-9]\d* Swift blocks; #{configuration}\)\. Evidence: /)
    when 'mac-interruption'
      log.include?("HistoryTransactionCrashTests testInterruptedGroupRecovery]' passed")
    else
      return false if log.match?(/^Test Case .* skipped |with [1-9]\d* tests? skipped/)

      suites = UndoKitNativeTestResults.required_bundles(@source).map { |name| "#{name}.xctest" }
      (suites + ['HistoryNativeRecoveryTests']).all? do |suite|
        log.include?("Test Suite '#{suite}' passed")
      end
    end
  end

  def native_completed?(receipt)
    if receipt['check'] == 'native-ios-debug'
      report = UndoKitCandidate.json(File.join(@output, 'native-ios-debug', 'report.json'))
      destination = report.fetch('destination')
      receipt['environment'].merge!('execution' => 'simulator', 'osVersion' => destination.fetch('runtimeVersion'),
                                    'osBuild' => destination.fetch('runtimeBuild'),
                                    'platform' => destination.fetch('name').include?('iPad') ? 'iPadOS' : 'iOS')
      return false unless report.values_at('configuration', 'xcodebuildExitStatus', 'errors') == ['Debug', 0, []] &&
                          report.dig('uikitBinding', 'passed').to_i.positive?
    else
      report = {}
      errors = UndoKitNativeTestResults.verify(File.join(@output, 'Mac.xcresult'), @output, report, source: @source)
      return false unless errors.empty?
    end
    report['result'] == 'Passed' && UndoKitNativeTestResults.required_bundles(@source).all? do |name|
      counts = report.fetch('bundles').fetch(name)
      counts['passed'].to_i.positive? && counts['failed'] == 0 && counts['skipped'] == 0
    end
  rescue RuntimeError, KeyError, JSON::ParserError, TypeError, NoMethodError => error
    receipt['observation'] = error.message
    false
  end

  def execute(id)
    log = File.join(@output, "#{id}.log")
    kind, route, configuration = QualificationPolicy::LOCAL_CHECKS.fetch(id)
    command = command_for(id, configuration)
    receipt = {'check' => id, 'configuration' => configuration, 'kind' => kind, 'route' => route}
    receipt['environment'] = environment
    identity = UndoKitToolchain.identity!(probe('xcodebuild', '-version'), probe('swift', '--version'))
    raise ArgumentError, 'runner compiler differs from candidate producer' unless identity == @producer
    receipt['toolchain'] = QualificationPolicy.toolchain_summary(identity)
    receipt['command'] = command
    success = system(*command, chdir: @source, out: log, err: [:child, :out])
    receipt['exitStatus'] = $?.exitstatus
    receipt['artifactSHA256'] = Digest::SHA256.file(log).hexdigest
    passed = success && (route == 'native-project' ? native_completed?(receipt) : completed?(id, configuration, File.read(log)))
    receipt.merge('status' => passed ? 'passed' : 'failed', 'artifact' => log)
  rescue ArgumentError => error
    receipt.merge('status' => 'failed', 'observation' => error.message)
  rescue Errno::ENOENT => error
    receipt.merge('status' => 'missing', 'observation' => error.message)
  end
end
