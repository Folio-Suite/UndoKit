# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'minitest/autorun'
require 'tmpdir'
require_relative 'qualification-fixture'

class QualificationRunnerTest < Minitest::Test
  include QualificationFixture

  def runner_fixture(directory)
    options = qualification_fixture(directory) do |fixture|
      root = fixture.fetch(:source)
      yield root if block_given?
      scripts = File.join(root, 'scripts')
      FileUtils.mkdir_p(scripts)
      package = File.join(scripts, 'test-package.sh')
      File.write(package, <<~'SH')
        #!/bin/sh
        echo "private diagnostics"
        if [ "$SKIP_RECOVERY" = yes ]; then
          echo "Test Case '-[UndoKitTests.HistoryNativeRecoveryTests testRecovery]' skipped (0.0 seconds)."
        fi
        if [ "$COMPLETE" = yes ] && [ "$*" = "--configuration debug --skip HistoryScaleTests" ]; then
          set -- --configuration release --skip HistoryScaleTests
        fi
        case "$*" in
          '--configuration debug --filter HistoryTransactionCrashTests')
            echo "Test Case '-[UndoKitTests.HistoryTransactionCrashTests testInterruptedGroupRecovery]' passed (0.4 seconds)." ;;
          '--configuration release --skip HistoryScaleTests')
            echo "Test Suite 'UndoKitTests.xctest' passed at 12:00."
            echo "Test Suite 'HistoryNativeRecoveryTests' passed at 12:00."
            echo "Test Suite 'UndoKitPersistenceTests.xctest' passed at 12:00." ;;
          *) echo 'Executed 0 tests' ;;
        esac
      SH
      File.chmod(0755, package)
      File.write(File.join(scripts, 'check-documentation-examples.rb'), <<~'DOCS')
        abort unless ARGV == %w[--configuration Debug] || (ENV['COMPLETE'] && ARGV == %w[--configuration Release])
        puts "Documentation examples passed (12 Swift blocks; #{ARGV.last}). Evidence: /private/runner"
      DOCS
      File.write(File.join(scripts, 'test-native-ios.rb'), <<~'IOS')
        require 'json'
        directory = ARGV.fetch(1)
        Dir.mkdir(directory)
        counts = {passed: 2, failed: 0, skipped: 0, total: 2}
        report = {configuration: 'Debug', xcodebuildExitStatus: 0, errors: [], result: 'Passed',
                  bundles: {UndoKitTests: counts, UndoKitPersistenceTests: counts}, uikitBinding: counts,
                  destination: {name: 'iPhone', runtimeVersion: '27.2', runtimeBuild: '24B8117'}}
        File.write(File.join(directory, 'report.json'), JSON.generate(report))
      IOS
      system('git', '-C', root, 'add', 'scripts', exception: true)
      system('git', '-C', root, '-c', 'user.name=Fixture', '-c', 'user.email=test@example.invalid',
             '-c', 'commit.gpgsign=false', 'commit', '-qm', 'Test runners', exception: true)
      fixture[:commit] = Open3.capture2('git', '-C', root, 'rev-parse', 'HEAD').first.strip
    end
    bin = options.fetch(:environment).fetch('PATH').split(':').first
    {
      'xcodebuild' => "Xcode 27.2\nBuild version 27B52",
      'swift' => 'Apple Swift version 6.4.2 (swiftlang-6.4.2.1.9 clang-2100.4.1.1)',
      'uname' => 'arm64',
      'sw_vers' => '15.6'
    }.each do |tool, response|
      file = File.join(bin, tool)
      File.write(file, <<~SH)
        #!/bin/sh
        if [ "$1" = "-buildVersion" ]; then echo 24G84; exit 0; fi
        echo '#{response}'
      SH
      File.chmod(0755, file)
    end
    xcrun = File.join(bin, 'xcrun')
    File.rename(xcrun, xcrun + '-fixture')
    File.write(xcrun, <<~'TOOL')
      #!/bin/sh
      if [ "$1" != xcresulttool ]; then exec "$0-fixture" "$@"; fi
      if [ "$4" = summary ]; then echo '{"result":"Passed","failedTests":0}'; exit 0; fi
      echo '{"testNodes":[{"nodeType":"Unit test bundle","name":"UndoKitTests","children":[{"nodeType":"Test Case","result":"Passed"}]},{"nodeType":"Unit test bundle","name":"UndoKitPersistenceTests","children":[{"nodeType":"Test Case","result":"Passed"}]}]}'
    TOOL
    File.chmod(0755, xcrun)
    options[:environment]['UNDOKIT_DERIVED_DATA'] = File.join(directory, 'cache')
    options
  end

  def check_result(options, name)
    out, error, status = qualify_command(options, '--run', name)
    assert_equal 1, status.exitstatus, out + error
    report = qualification_report(options)
    refute report.fetch('readyForApproval')
    refute_includes JSON.generate(report), options.fetch(:candidate)
    report.fetch('checks').find { |row| row['check'] == name }
  end

  def test_verifies_exact_archive_with_the_candidate_verifier
    Dir.mktmpdir do |directory|
      options = runner_fixture(directory)
      check = check_result(options, 'candidate-integrity')
      assert_equal 'passed', check.fetch('status')
      assert_equal 'inspection', check.fetch('kind')
      assert_equal '24G84', check.dig('environment', 'osBuild')
      private_path = File.join(options[:output], 'private', 'repeatable-results.json')
      receipt = JSON.parse(File.read(private_path)).fetch('checks').first
      assert_equal ['verify', '--candidate', File.realpath(options[:candidate])], receipt.fetch('command').last(3)
      assert_equal Digest::SHA256.file(receipt.fetch('artifact')).hexdigest, receipt.fetch('artifactSHA256')
    end
  end

  def test_requires_actual_history_execution_and_separate_interruption_evidence
    Dir.mktmpdir do |directory|
      options = runner_fixture(directory)
      out, error, status = qualify_command(options, '--run', 'history-package-release',
                                         '--run', 'history-package-debug', '--run', 'mac-interruption')
      assert_equal 1, status.exitstatus, out + error
      report = qualification_report(options)
      results = report.fetch('checks').map { |row| [row['check'], row['status']] }.to_h
      assert_equal 'passed', results['history-package-release']
      assert_equal 'failed', results['history-package-debug']
      assert_equal 'passed', results['mac-interruption']
      refute_includes JSON.generate(report), 'private diagnostics'
    end
  end

  def test_documentation_compiles_the_requested_configuration_without_claiming_runtime_coverage
    Dir.mktmpdir do |directory|
      check = check_result(runner_fixture(directory), 'docc-examples-debug')
      assert_equal 'passed', check.fetch('status')
      assert_equal 'Debug', check.fetch('configuration')
      assert_equal 'build', check.fetch('kind')
    end
  end

  def test_skipped_recovery_behavior_blocks_a_green_package_suite
    Dir.mktmpdir do |directory|
      options = runner_fixture(directory)
      options[:environment]['SKIP_RECOVERY'] = 'yes'
      assert_equal 'failed', check_result(options, 'history-package-release').fetch('status')
    end
  end

  def test_rejects_a_different_swift_build_with_the_same_version_number
    Dir.mktmpdir do |directory|
      options = runner_fixture(directory)
      bin = options[:environment]['PATH'].split(':').first
      File.write(File.join(bin, 'swift'), "#!/bin/sh\necho 'Apple Swift version 6.4.2 (swiftlang-6.4.2.1.10 clang-2100.4.1.1)'\n")
      check = check_result(options, 'history-package-release')
      assert_equal 'failed', check.fetch('status')
    end
  end

  def test_native_debug_runs_keep_manual_release_behavior_open
    Dir.mktmpdir do |directory|
      options = runner_fixture(directory)
      out, error, status = qualify_command(options, '--run', 'native-ios-debug', '--run', 'native-mac-debug')
      assert_equal 1, status.exitstatus, out + error
      checks = qualification_report(options).fetch('checks').to_h { |row| [row['check'], row] }
      assert_equal 'passed', checks.dig('native-ios-debug', 'status')
      assert_equal '24B8117', checks.dig('native-ios-debug', 'environment', 'osBuild')
      assert_equal 'passed', checks.dig('native-mac-debug', 'status')
      %w[iphone-current ipad-current macos-current].each { |id| assert_equal 'missing', checks.dig(id, 'status') }
    end
  end

  def test_complete_candidate_becomes_reviewable_without_granting_publication
    Dir.mktmpdir do |directory|
      options = runner_fixture(directory) { |root| establish_release(root) }
      options[:environment]['COMPLETE'] = 'yes'
      source = options.fetch(:source)
      options[:branch] = 'maintenance/0.2'
      git(source, 'update-ref', 'refs/remotes/origin/maintenance/0.2', 'HEAD')
      releases = save(directory, 'releases', [{tagName: '0.1.0', isDraft: false, isPrerelease: false, isLatest: true}])
      reviews = save(directory, 'reviews', {schemaVersion: 1, amendments: [], results: []})
      qualify_command(options, '--releases', releases, '--reviews', reviews)
      preview = qualification_report(options)
      assert_equal 'recovery-patch', preview['profile'], preview['forwardPorts'].inspect
      recovery = preview.fetch('checks').select { |row| row['check'].start_with?('recovery-') }
      assert_equal %w[recovery-fresh-reopen recovery-refusal], recovery.map { |row| row['check'] }.sort
      assert recovery.all? { |row| row['required'] && row['status'] == 'missing' }
      identity = preview.fetch('candidate').slice('branch', 'sourceCommit', 'candidateID', 'manifestSHA256', 'archiveSHA256')
      manual = preview.fetch('checks').select { |row| row['required'] && row['classification'] == 'manual' }
      receipts = manual.map { |row| receipt(directory, options[:commit], row) }
      packet = save(directory, 'packet', {schemaVersion: 1, candidate: identity, checks: receipts})
      options[:output] = File.join(directory, 'complete')
      out, error, status = qualify_command(options, '--run', 'all', '--evidence', packet,
        '--current-macos', '26.0', '--current-ios', '26.0', '--current-ipados', '26.0',
        '--releases', releases, '--reviews', reviews)
      assert File.file?(File.join(options[:output], 'qualification.json')), out + error
      report = qualification_report(options)
      outstanding = report.fetch('checks').select { |row| row['required'] && row['status'] != 'passed' }
      assert_empty outstanding
      assert status.success?, out + error
      assert report.fetch('readyForApproval')
      refute_includes JSON.generate(report), 'private diagnostics'
      assert_equal 'not-yet-qualified', JSON.parse(File.read(File.join(options[:candidate], 'manifest.json')))['qualificationStatus']
    end
  end

  private

  def git(root, *args)
    output, status = Open3.capture2e('git', '-C', root, '-c', 'user.name=Fixture', '-c', 'user.email=test@example.invalid',
                                   '-c', 'commit.gpgsign=false', '-c', 'tag.gpgsign=false', *args)
    raise output unless status.success?
    output.strip
  end

  def establish_release(root)
    config = File.join(root, 'Project.xcconfig')
    File.write(config, "MARKETING_VERSION = 0.1.0\nCURRENT_PROJECT_VERSION = 8\n")
    git(root, 'add', '.')
    git(root, 'commit', '-qm', 'Published')
    git(root, 'tag', '-a', '0.1.0', '-m', 'Synthetic tag')
    git(root, 'update-ref', 'refs/remotes/origin/maintenance/0.1', 'HEAD')
    published = git(root, 'rev-parse', 'HEAD')
    git(root, 'checkout', '-qb', 'maintenance/0.2')
    File.write(config, "MARKETING_VERSION = 0.2.0\nCURRENT_PROJECT_VERSION = 9\n")
    git(root, 'commit', '-qam', 'Qualification cut')
    cut = git(root, 'rev-parse', 'HEAD')
    git(root, 'checkout', '-q', 'main')
    git(root, 'merge', '--ff-only', 'maintenance/0.2')
    registry = File.join(root, '.github/repository')
    FileUtils.mkdir_p(registry)
    save(registry, 'release-lines', {schemaVersion: 1, lines: [
      {line: '0.1', state: 'supported', branch: 'maintenance/0.1', startCommit: published,
       publishedVersion: '0.1.0', publishedBuild: '8', targetVersion: '0.1.1'},
      {line: '0.2', state: 'qualifying', branch: 'maintenance/0.2', startCommit: cut, targetVersion: '0.2.0'},
      {line: '0.3', state: 'development', branch: 'main', targetVersion: '0.3.0'}
    ]})
    git(root, 'add', '.')
    git(root, 'commit', '-qm', 'Review lines')
    git(root, 'update-ref', 'refs/remotes/origin/main', 'HEAD')
    git(root, 'checkout', '-q', 'maintenance/0.2')
    records = File.join(root, '.github/maintenance/0.2')
    FileUtils.mkdir_p(records)
    save(records, '127', {line: '0.2', issue: 127, forward_ports: [
      {required_by: '0.3.0', issue: 130, regression: 'Refuse ordinary edits after reconciliation and reopen.'}
    ]})
    git(root, 'add', '.')
  end

  def save(directory, name, content)
    path = File.join(directory, "#{name}.json")
    File.write(path, JSON.generate(content))
    path
  end

  def artifact(directory, name, content)
    path = save(directory, name, content)
    {path: File.basename(path), sha256: Digest::SHA256.file(path).hexdigest}
  end

  def receipt(directory, commit, row)
    name = row.fetch('check')
    platform = case name
               when /iphone|scale-ios|mobile/ then 'iOS'
               when /ipad/ then 'iPadOS'
               else 'macOS'
               end
    os = name.end_with?('-floor') ? (platform == 'macOS' ? '14.0' : '17.0') : '26.0'
    env = {platform: platform, osVersion: os, osBuild: platform == 'macOS' ? '25A354' : '23A343',
           execution: platform == 'macOS' ? 'hardware' : 'simulator', architecture: 'arm64'}
    evidence = row.slice('check', 'kind', 'configuration', 'route').merge(status: 'passed', environment: env,
      toolchain: {xcodeVersion: '27.2', xcodeBuild: '27B52', swiftVersion: '6.4.2'}, observation: 'private diagnostics')
    data = {test: name}
    data = scale_report(directory, commit, evidence, name == 'scale-ios') if row['kind'] == 'scale'
    evidence.merge(artifact: artifact(directory, name, data))
  end

  def scale_report(directory, commit, receipt, ios)
    hashes = {'ScaleProbe' => 'a' * 64}
    base = {sourceHead: commit, sourceDirtyPaths: [], toolchain: "Xcode 27.2\nBuild version 27B52",
            swift: 'Apple Swift version 6.4.2', configuration: 'Release', artifactSHA256: hashes}
    runs = [11, 12, 13].map do |seed|
      metrics = {peakResidentBytes: 100, peakOwnedAllocatedBytes: 100, installedArtifactSHA256: hashes}
      workload = metrics.merge(groups: 10_000, seed: seed, processID: 1, controlledLimitRefusalVerified: true,
        phases: {total: 60}, maximumOrdinaryHeartbeatGapSeconds: 0.2, platform: ios ? 'iOS Simulator' : 'macOS',
        os: "Version 26.0 (Build #{receipt[:environment][:osBuild]})")
      samples = 10.times.map do |index|
        metrics.merge(processID: 2 + index, hostValue: seed * 100_000 + 20_000, deliveries: 10_102, members: 11_112,
                      canUndo: true, canRedo: false, totalSeconds: 1)
      end
      {seed: seed, workload: workload, phase: 'completed', elapsedSecondsIncludingReopens: 70,
       peakCombinedRSSBytes: 100, peakFullOwnedAllocatedBytes: 100, (ios ? :freshProcessSamples : :reopens) => samples}
    end
    if ios
      build = base.merge(sdk: 'iphonesimulator', profile: 'simulator-full', buildSucceeded: true)
      receipt[:buildManifest] = artifact(directory, 'build', build)
      {result: 'simulator_evidence_complete_for_review', buildManifestSHA256: receipt[:buildManifest][:sha256], runs: runs}
    else
      base.merge(result: 'mac_workload_completed', architecture: 'arm64', os: "ProductVersion: 26.0\nBuildVersion: 25A354",
        budgetsDeclaredBeforeBuild: true, runs: runs, options: {groups: 10_000, seed: 11, repetitions: 3, reopens: 10,
        seconds: 600, rss: 2 * 1024**3, disk: 12 * 1024**3, free: 20 * 1024**3})
    end
  end
end
