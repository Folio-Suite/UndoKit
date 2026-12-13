# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'open3'
require 'fileutils'
require 'rbconfig'

class QualificationRunners
  CHECKS = %w[candidate-integrity history-package-debug history-package-release mac-interruption docc-examples-debug docc-examples-release].freeze

  def initialize(source:, candidate:, output:)
    @source = source
    @candidate = candidate
    @output = output
  end

  def run(check_ids)
    FileUtils.mkdir_p(@output, mode: 0700)
    check_ids.map do |id|
      raise ArgumentError, "unknown qualification runner #{id}" unless CHECKS.include?(id)
      execute(id)
    end
  end

  private

  def probe(*args)
    value, status = Open3.capture2e(*args)
    raise ArgumentError, "cannot identify #{args.first}" unless status.success?
    value.strip
  end

  def toolchain
    xcode = probe('xcodebuild', '-version')
    swift = probe('swift', '--version')
    {'xcodeVersion' => xcode[/^Xcode ([\d.]+)$/, 1], 'xcodeBuild' => xcode[/^Build version (\w+)$/, 1],
     'swiftVersion' => swift[/Apple Swift version ([\d.]+)/, 1]}
  end

  def environment
    {'platform' => 'macOS', 'execution' => 'host', 'architecture' => probe('uname', '-m'),
     'osVersion' => probe('sw_vers', '-productVersion'), 'osBuild' => probe('sw_vers', '-buildVersion')}
  end

  def plan(id)
    config = id.end_with?('-release') ? 'Release' : 'Debug'
    case id
    when 'docc-examples-debug', 'docc-examples-release'
      [config, 'build', 'documentation', [RbConfig.ruby, 'scripts/check-documentation-examples.rb', '--configuration', config]]
    when 'candidate-integrity'
      ['Release', 'inspection', 'candidate-archive',
       [RbConfig.ruby, File.join(__dir__, 'candidate.rb'), 'verify', '--candidate', @candidate]]
    else
      # Scale has separate evidence and resource budgets.
      filter = id == 'mac-interruption' ? %w[--filter HistoryTransactionCrashTests] : %w[--skip HistoryScaleTests]
      [config, 'runtime', 'source-package', ['scripts/test-package.sh', '--configuration', config.downcase, *filter]]
    end
  end

  def completed?(id, log)
    case id
    when 'candidate-integrity'
      log.include?('Verified candidate ')
    when 'docc-examples-debug', 'docc-examples-release'
      configuration = id.end_with?('-release') ? 'Release' : 'Debug'
      log.match?(/^Documentation examples passed \([1-9]\d* Swift blocks; #{configuration}\)\. Evidence: /)
    when 'mac-interruption'
      log.include?("HistoryTransactionCrashTests testInterruptedGroupRecovery]' passed")
    else
      return false if log.match?(/^Test Case .* skipped |with [1-9]\d* tests? skipped/)

      %w[UndoKitTests.xctest UndoKitPersistenceTests.xctest HistoryNativeRecoveryTests].all? do |suite|
        log.include?("Test Suite '#{suite}' passed")
      end
    end
  end

  def execute(id)
    log = File.join(@output, "#{id}.log")
    configuration, kind, route, command = plan(id)
    receipt = {'check' => id, 'configuration' => configuration, 'kind' => kind, 'route' => route}
    receipt['environment'] = environment
    receipt['toolchain'] = toolchain
    success = system(*command, chdir: @source, out: log, err: [:child, :out])
    passed = success && completed?(id, File.read(log))
    receipt.merge('status' => passed ? 'passed' : 'failed', 'artifact' => log)
  rescue Errno::ENOENT, ArgumentError => error
    receipt.merge('status' => 'missing', 'observation' => error.message)
  end
end
