# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'minitest/autorun'
require 'tmpdir'
require_relative 'qualification-fixture'

class ReleaseQualificationTest < Minitest::Test
  include QualificationFixture

  def test_lists_missing_mandatory_evidence_for_the_exact_unmodified_candidate
    Dir.mktmpdir('undokit-qualification-test-') do |directory|
      options = qualification_fixture(directory)
      manifest_path = File.join(options.fetch(:candidate), 'manifest.json')
      manifest = JSON.parse(File.read(manifest_path))
      stdout, stderr, status = qualify_command(options)
      assert_equal 1, status.exitstatus, stdout + stderr

      report = qualification_report(options)
      assert_equal options.fetch(:commit), report.dig('candidate', 'sourceCommit')
      assert_equal options.fetch(:manifest_sha256), report.dig('candidate', 'manifestSHA256')
      assert_equal manifest.fetch('candidateID'), report.dig('candidate', 'candidateID')
      assert_equal manifest.fetch('archiveSHA256'), report.dig('candidate', 'archiveSHA256')
      refute report.fetch('readyForApproval')
      assert_equal 'missing', report.fetch('checks').find { |check| check['check'] == 'macos-floor' }.fetch('status')
      summary = File.read(File.join(options.fetch(:output), 'review-summary.md'))
      assert_includes summary, 'macos-floor'
      assert_includes summary, '**Producer** Xcode 27.2 (27B52), Apple Swift 6.4.2'
      assert_equal options.fetch(:manifest_sha256), Digest::SHA256.file(manifest_path).hexdigest
      refute_includes stdout + summary + JSON.generate(report), directory
    end
  end

  def test_recovery_patch_requires_distinct_refusal_and_reopen_evidence
    Dir.mktmpdir('undokit-recovery-qualification-') do |directory|
      options = qualification_fixture(directory)
      stdout, stderr, status = qualify_command(options, '--profile', 'recovery-patch')
      assert_equal 1, status.exitstatus, stdout + stderr
      checks = qualification_report(options).fetch('checks').to_h { |check| [check.fetch('check'), check] }
      %w[recovery-refusal recovery-fresh-reopen].each do |name|
        assert_equal 'missing', checks.fetch(name).fetch('status')
        assert checks.fetch(name).fetch('required')
      end

      receipt = {'check' => 'recovery-refusal', 'kind' => 'runtime', 'route' => 'binary-xcframework',
                 'observation' => 'Discard and reconciliation refused ordinary edits. History and receipts were unchanged.'}
      evidence = manual_evidence(directory, options, receipt, {'refusal' => 'observed'})
      options[:output] = File.join(directory, 'after-refusal')
      stdout, stderr, status = qualify_command(options, '--profile', 'recovery-patch', '--evidence', evidence)
      assert_equal 1, status.exitstatus, stdout + stderr
      checks = qualification_report(options).fetch('checks').to_h { |check| [check.fetch('check'), check] }
      assert_equal 'passed', checks.fetch('recovery-refusal').fetch('status')
      assert_equal 'missing', checks.fetch('recovery-fresh-reopen').fetch('status')
    end
  end

  def test_simulator_smoke_result_cannot_pass_the_full_scale_gate
    Dir.mktmpdir('undokit-qualification-smoke-') do |directory|
      options = qualification_fixture(directory)
      receipt = {'check' => 'scale-ios', 'kind' => 'scale', 'route' => 'native-project',
                 'environment' => {'platform' => 'iOS', 'osVersion' => '26.0', 'osBuild' => '23A343',
                                   'execution' => 'simulator', 'architecture' => 'arm64'}}
      evidence = manual_evidence(directory, options, receipt, {'result' => 'simulator_smoke_completed', 'groups' => 100})
      stdout, stderr, status = qualify_command(options, '--evidence', evidence)
      assert_equal 1, status.exitstatus, stdout + stderr
      report = qualification_report(options)
      result = report.fetch('checks').find { |check| check['check'] == 'scale-ios' }
      assert_equal 'failed', result.fetch('status')
      assert_equal 'scale-evidence-incomplete', result.fetch('reason')
      refute report.fetch('readyForApproval')
    end
  end

  def test_architecture_build_cannot_supply_floor_os_execution
    Dir.mktmpdir('undokit-qualification-build-') do |directory|
      options = qualification_fixture(directory)
      receipt = {'check' => 'macos-floor', 'kind' => 'build', 'route' => 'native-project',
                 'environment' => {'platform' => 'macOS', 'osVersion' => '14.7', 'osBuild' => '23H124',
                                   'execution' => 'vm', 'architecture' => 'arm64'}}
      evidence = manual_evidence(directory, options, receipt, {'actualResult' => 'build'})
      stdout, stderr, status = qualify_command(options, '--evidence', evidence)
      assert_equal 1, status.exitstatus, stdout + stderr
      check = qualification_report(options).fetch('checks').find { |row| row['check'] == 'macos-floor' }
      assert_equal %w[failed wrong-method-route-or-configuration], check.values_at('status', 'reason')
    end
  end

  def test_mobile_interruption_cannot_pass_from_a_macos_host
    Dir.mktmpdir('undokit-qualification-interruption-') do |directory|
      options = qualification_fixture(directory)
      receipt = {'check' => 'mobile-interruption', 'kind' => 'runtime', 'route' => 'native-project'}
      evidence = manual_evidence(directory, options, receipt, {'actualResult' => 'host test'})
      stdout, stderr, status = qualify_command(options, '--evidence', evidence)
      assert_equal 1, status.exitstatus, stdout + stderr
      check = qualification_report(options).fetch('checks').find { |row| row['check'] == 'mobile-interruption' }
      assert_equal %w[failed wrong-runtime], check.values_at('status', 'reason')
    end
  end

  def test_physical_waiver_requires_the_independently_reviewed_candidate_decision
    Dir.mktmpdir('undokit-qualification-waiver-') do |directory|
      options = qualification_fixture(directory)
      authority = 'https://github.com/Folio-Suite/UndoKit/issues/149#issuecomment-1'
      receipt = {'check' => 'physical-behavior', 'status' => 'waived', 'limitation' => 'file-protection',
                 'authority' => authority, 'observation' => 'Candidate scope decision retained for review.'}
      evidence = manual_evidence(directory, options, receipt, {'unreviewed' => true})
      stdout, stderr, status = qualify_command(options, '--evidence', evidence)
      assert_equal 1, status.exitstatus, stdout + stderr
      check = qualification_report(options).fetch('checks').find { |row| row['check'] == 'physical-behavior' }
      assert_equal %w[failed no-applicable-waiver-authority], check.values_at('status', 'reason')
      assert check.fetch('required')

      identity = JSON.parse(File.read(evidence)).fetch('candidate')
      decision = {'schemaVersion' => 1, 'candidate' => identity, 'authority' => authority, 'limitation' => 'file-protection',
                  'maintainer' => 'Private Reviewer', 'rationale' => 'Private decision details', 'decision' => 'accepted'}
      evidence = manual_evidence(directory, options, receipt, decision.merge('candidate' => identity.merge('sourceCommit' => '0' * 40)))
      digest = JSON.parse(File.read(evidence)).dig('checks', 0, 'artifact', 'sha256')
      options[:output] = File.join(directory, 'stale-waiver')
      stdout, stderr, status = qualify_command(options, '--evidence', evidence, '--reviewed-waiver', digest)
      assert_equal 1, status.exitstatus, stdout + stderr
      check = qualification_report(options).fetch('checks').find { |row| row['check'] == 'physical-behavior' }
      assert_equal 'failed', check.fetch('status')

      evidence = manual_evidence(directory, options, receipt, decision)
      reviewed = JSON.parse(File.read(evidence)).dig('checks', 0, 'artifact', 'sha256')
      options[:output] = File.join(directory, 'unreviewed-waiver')
      stdout, stderr, status = qualify_command(options, '--evidence', evidence, '--reviewed-waiver', digest)
      assert_equal 1, status.exitstatus, stdout + stderr
      check = qualification_report(options).fetch('checks').find { |row| row['check'] == 'physical-behavior' }
      assert_equal 'failed', check.fetch('status')

      options[:output] = File.join(directory, 'reviewed-waiver')
      stdout, stderr, status = qualify_command(options, '--evidence', evidence, '--reviewed-waiver', reviewed)
      assert_equal 1, status.exitstatus, stdout + stderr
      report = qualification_report(options)
      check = report.fetch('checks').find { |row| row['check'] == 'physical-behavior' }
      assert_equal 'waived', check.fetch('status')
      assert_equal authority, check.fetch('authority')
      refute check.fetch('required')
      summary = File.read(File.join(options.fetch(:output), 'review-summary.md'))
      assert_includes summary, authority
      refute_includes JSON.generate(report) + summary, 'Private Reviewer'
      refute_includes JSON.generate(report) + summary, 'Private decision details'
    end
  end

  def test_surfaces_advisory_measurements_without_private_diagnostics
    Dir.mktmpdir('undokit-qualification-advisory-') do |directory|
      options = qualification_fixture(directory)
      receipt = {'check' => 'scale-performance', 'kind' => 'advisory', 'route' => 'source-package',
                 'status' => 'advisory', 'measurements' => {'groups' => 100_000, 'reopenP95Seconds' => 0.45,
                                                          'privateNote' => 'excluded-private-diagnostic'}}
      evidence = manual_evidence(directory, options, receipt, {'actualResult' => 'advisory run'})
      stdout, stderr, status = qualify_command(options, '--evidence', evidence)
      assert_equal 1, status.exitstatus, stdout + stderr
      check = qualification_report(options).fetch('checks').find { |row| row['check'] == 'scale-performance' }
      assert_equal 'advisory', check.fetch('status')
      assert_equal({'groups' => 100_000, 'reopenP95Seconds' => 0.45}, check.fetch('measurements'))
    end
  end

  def test_uses_exact_candidate_m10_review_and_retains_later_destinations
    Dir.mktmpdir('undokit-qualification-forward-port-') do |directory|
      patch_commit = nil
      regression = 'Refuse ordinary edits after Discard and reconcile of an unsupported Draft Journal.'
      options = qualification_fixture(directory) do |fixture|
        source = fixture.fetch(:source)
        commit = lambda do |version, build|
          File.write(File.join(source, 'Project.xcconfig'), "MARKETING_VERSION = #{version}\nCURRENT_PROJECT_VERSION = #{build}\n")
          git(source, 'add', '.')
          git(source, 'commit', '-qm', version)
          git(source, 'rev-parse', 'HEAD')
        end
        base = commit.call('0.1.0', '5')
        git(source, 'tag', '-a', '0.1.0', '-m', 'synthetic release')
        git(source, 'checkout', '-qb', 'maintenance/0.1')
        record = File.join(source, '.github', 'maintenance', '0.1', '127.json')
        FileUtils.mkdir_p(File.dirname(record))
        File.write(record, JSON.generate(line: '0.1', issue: 127, forward_ports: [
          {required_by: '0.2.0', issue: 130, regression: regression},
          {required_by: '0.3.0', issue: 131, regression: regression}
        ]))
        patch_commit = commit.call('0.1.1', '6')
        git(source, 'update-ref', 'refs/remotes/origin/maintenance/0.1', patch_commit)
        fixture[:branch] = 'maintenance/0.2'
        git(source, 'checkout', '-qb', fixture[:branch], base)
        fixture[:commit] = commit.call('0.2.0', '9')
        git(source, 'update-ref', 'refs/remotes/origin/maintenance/0.2', fixture.fetch(:commit))
        git(source, 'checkout', '-q', 'main')
        registry = File.join(source, '.github', 'repository', 'release-lines.json')
        FileUtils.mkdir_p(File.dirname(registry))
        File.write(registry, JSON.generate(schemaVersion: 1, lines: [
          {line: '0.1', branch: 'maintenance/0.1', state: 'supported', startCommit: base,
           publishedVersion: '0.1.0', publishedBuild: '5', targetVersion: '0.1.1'},
          {line: '0.2', branch: 'maintenance/0.2', state: 'qualifying', startCommit: fixture.fetch(:commit), targetVersion: '0.2.0'},
          {line: '0.3', branch: 'main', state: 'development', targetVersion: '0.3.0'}
        ]))
        main = commit.call('0.3.0', '10')
        git(source, 'update-ref', 'refs/remotes/origin/main', main)
        git(source, 'checkout', '-q', fixture.fetch(:branch))
      end
      releases = File.join(directory, 'releases.json')
      File.write(releases, JSON.generate([{tagName: '0.1.0', isDraft: false, isPrerelease: false, isLatest: true}]))
      reviews = File.join(directory, 'reviews.json')
      File.write(reviews, JSON.generate(schemaVersion: 1, amendments: [], results: []))
      stdout, stderr, status = qualify_command(options, '--releases', releases, '--reviews', reviews)
      assert_equal 1, status.exitstatus, stdout + stderr
      assert_equal %w[blocked pending], qualification_report(options).dig('forwardPorts', 'destinations').map { |entry| entry['status'] }

      case_name = 'unsupportedDraftJournalKeepsHistoryBlocked'
      obligation = {sourceLine: '0.1', sourceIssue: 127, sourceCommit: patch_commit, requiredBy: '0.2.0',
                    regression: regression, case: case_name}
      evidence = File.join(directory, 'regression.json')
      candidate = {branch: options.fetch(:branch), version: '0.2.0', commit: options.fetch(:commit)}
      File.write(evidence, JSON.generate(schemaVersion: 1, candidate: candidate, obligation: obligation, status: 'passed',
        observation: 'Both recovery paths left durable host state and receipts unchanged.', artifact: 'Private test log'))
      result = obligation.merge(candidateVersion: '0.2.0', kind: 'test', mapping: 'Renamed test covers both paths and receipt invariants.',
        submittedBy: 'Operator', reviewedBy: 'Reviewer', review: 'https://example.invalid/review',
        evidence: {path: File.basename(evidence), sha256: Digest::SHA256.file(evidence).hexdigest})
      File.write(reviews, JSON.generate(schemaVersion: 1, amendments: [], results: [result]))
      options[:output] = File.join(directory, 'reviewed')
      stdout, stderr, status = qualify_command(options, '--releases', releases, '--reviews', reviews)
      assert_equal 1, status.exitstatus, stdout + stderr
      audit = qualification_report(options).fetch('forwardPorts')
      assert_equal 'pass', audit.fetch('status')
      assert_equal %w[satisfied pending], audit.fetch('destinations').map { |entry| entry['status'] }
      refute_includes JSON.generate(audit), File.basename(evidence)
      refute_includes JSON.generate(audit), 'Private test log'
    end
  end

  private

  def git(root, *arguments)
    output, status = Open3.capture2e('git', '-C', root, '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid',
                                   '-c', 'commit.gpgsign=false', '-c', 'tag.gpgsign=false', *arguments)
    assert status.success?, output
    output.strip
  end

  def manual_evidence(directory, options, receipt, artifact)
    candidate = JSON.parse(File.read(File.join(options.fetch(:candidate), 'manifest.json')))
    identity = candidate.slice('sourceCommit', 'candidateID', 'archiveSHA256')
    identity['manifestSHA256'] = options.fetch(:manifest_sha256)
    identity['branch'] = options.fetch(:branch)
    artifact_path = File.join(directory, 'retained-artifact.json')
    File.write(artifact_path, JSON.generate(artifact))
    check = {'status' => 'passed', 'configuration' => 'Release',
             'toolchain' => {'xcodeVersion' => '27.2', 'xcodeBuild' => '27B52', 'swiftVersion' => '6.4.2'},
             'environment' => {'platform' => 'macOS', 'osVersion' => '26.0', 'osBuild' => '25A354',
                               'execution' => 'host', 'architecture' => 'arm64'},
             'observation' => 'Synthetic test observation',
             'artifact' => {'path' => File.basename(artifact_path), 'sha256' => Digest::SHA256.file(artifact_path).hexdigest}}
    path = File.join(directory, 'manual.json')
    File.write(path, JSON.generate('schemaVersion' => 1, 'candidate' => identity, 'checks' => [check.merge(receipt)]))
    path
  end
end
