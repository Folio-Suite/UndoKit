# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'digest'
require 'fileutils'
require 'json'
require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'tmpdir'
require 'tempfile'

class ForwardPortAuditTest < Minitest::Test
  CLI = File.join(__dir__, 'forward-port-audit.rb')
  REGISTRY = '.github/repository/release-lines.json'
  RECORD = '.github/maintenance/1.0/127.json'
  REGRESSION = 'Block ordinary edits after discardDraft and reconcile of an unsupported Draft Journal. Verify unchanged host state and receipts.'

  def setup
    @directory = Dir.mktmpdir('undokit-forward-port-audit')
    @source = File.join(@directory, 'source')
    @reviews = File.join(@directory, 'reviews.json')
    @releases = File.join(@directory, 'releases.json')
    FileUtils.mkdir_p(@source)
    git('init', '-q', '-b', 'main')
    git('config', 'user.name', 'Fixture')
    git('config', 'user.email', 'fixture@example.invalid')
    git('config', 'commit.gpgsign', 'false')
    git('config', 'tag.gpgsign', 'false')
    config('1.0.0', 5)
    write('UndoKit/HistorySession.swift', 'published implementation')
    @base = commit('published source')
    git('tag', '-a', '1.0.0', '-m', 'fixture release')
    git('checkout', '-qb', 'maintenance/1.1')
    config('1.1.0', 7)
    @cut = commit('qualifying branch cut')
    git('checkout', '-qb', 'maintenance/1.0', @base)
    config('1.0.1', 6)
    write('UndoKit/HistorySession.swift', 'maintenance implementation')
    write(RECORD, JSON.generate(line: '1.0', issue: 127, forward_ports: [
      {required_by: '1.1.0', issue: 130, regression: REGRESSION},
      {required_by: '1.2.0', issue: 131, regression: REGRESSION}
    ]))
    @patch = commit('repair unsupported Draft Journal')
    git('checkout', 'main')
    write_registry
    File.write(@releases, JSON.generate([{tagName: '1.0.0', isDraft: false, isPrerelease: false, isLatest: true}]))
    write_reviews
  end

  def teardown
    FileUtils.remove_entry(@directory)
  end

  def test_patch_tracks_pending_destinations_and_newer_candidate_requires_its_own_result
    patch, patch_status = audit(branch: 'maintenance/1.0', version: '1.0.1', commit: @patch)
    assert patch_status.success?, patch
    fix = patch.fetch('fixes').fetch(0)
    assert_equal({
      'line' => '1.0', 'branch' => 'maintenance/1.0', 'issue' => 127, 'record' => RECORD,
      'commit' => @patch, 'publishedIn' => nil
    }, fix.fetch('source'))
    assert_equal [%w[1.1.0 maintenance/1.1 pending], %w[1.2.0 main pending]],
                 dispositions(patch)
    qualifying, status = audit
    refute status.success?
    assert_equal [%w[1.1.0 maintenance/1.1 blocked], %w[1.2.0 main pending]],
                 dispositions(qualifying)
    assert_includes qualifying.fetch('fixes').first.fetch('destinations').first.fetch('reason'), 'candidate-specific result'
  end

  def test_reviewed_renamed_test_proves_the_regression_on_the_exact_candidate
    write_reviews(results: [result])
    report, status = audit
    assert status.success?, report
    assert_equal [%w[1.1.0 maintenance/1.1 satisfied], %w[1.2.0 main pending]], dispositions(report)
    evidence = report.fetch('fixes').first.fetch('destinations').first.fetch('evidence')
    assert_equal 'Independent qualification reviewer', evidence.fetch('reviewedBy')
    assert_includes evidence.fetch('observation'), 'unchanged state and receipts'
  end

  def test_fix_pending_at_cut_needs_a_reviewed_amendment_for_the_new_development_line
    git('checkout', 'maintenance/1.0')
    original = JSON.parse(File.read(File.join(@source, RECORD)))
    original.fetch('forward_ports').pop
    write(RECORD, JSON.generate(original))
    git('add', RECORD)
    git('commit', '--amend', '--no-edit')
    @patch = git('rev-parse', 'HEAD')
    git('checkout', 'main')
    config('1.2.0', 8)
    main = commit('1.2 development')
    write_reviews(results: [result])
    report, status = audit
    assert status.success?, report
    assert_equal [%w[1.1.0 maintenance/1.1 satisfied], %w[1.2.0 main pending]], dispositions(report)

    report, status = audit(branch: 'main', version: '1.2.0', commit: main)
    assert_equal 1, status.exitstatus
    assert_includes report.fetch('fixes').first.fetch('destinations').last.fetch('reason'), 'reviewed amendment'

    amendment = {sourceLine: '1.0', sourceIssue: 127, sourceCommit: @patch, requiredBy: '1.2.0',
      issue: 131, regression: REGRESSION, reason: '1.2 became a separate development line during 1.1 qualification.',
      submittedBy: 'Maintainer', reviewedBy: 'Independent reviewer', review: 'https://example.invalid/amendment'}
    write_reviews(amendments: [amendment], results: [result(branch: 'main', version: '1.2.0', commit: main, required: '1.2.0')])
    report, status = audit(branch: 'main', version: '1.2.0', commit: main)
    assert status.success?, report
    assert_equal [%w[1.1.0 maintenance/1.1 pending], %w[1.2.0 main satisfied]], dispositions(report)
    destination = report.dig('fixes', 0, 'destinations').find { |item| item['requiredBy'] == '1.2.0' }
    assert_equal amendment[:review], destination.dig('amendment', 'review')
  end

  def test_publication_recheck_ignores_prose_but_blocks_a_late_merged_fix
    write_reviews(results: [result])
    approved = File.join(@directory, 'approved.json')
    report, status = audit
    assert status.success?, report
    File.write(approved, JSON.generate(report))
    assert audit(approved: approved).last.success?
    git('checkout', 'maintenance/1.0')
    write('docs/support.md', 'source line documentation change')
    commit('source line prose')
    assert audit(approved: approved).last.success?

    write('UndoKit/HistorySession.swift', 'another production fix')
    write('.github/maintenance/1.0/128.json', JSON.generate(line: '1.0', issue: 128, forward_ports: [
      {required_by: '1.1.0', issue: 132, regression: 'Exercise the late repair.'},
      {required_by: '1.2.0', issue: 133, regression: 'Exercise the late repair.'}
    ]))
    late = commit('late repair')
    recheck, status = audit(approved: approved)
    assert_equal 1, status.exitstatus
    assert_includes recheck.fetch('historyErrors').last.fetch('reason'), 'differ from the approved audit'
    late_fix = recheck.fetch('fixes').find { |fix| fix.dig('source', 'issue') == 128 }
    assert_equal late, late_fix.dig('source', 'commit')
    assert_equal 132, late_fix.fetch('destinations').first.fetch('issue')
    assert_includes late_fix.fetch('destinations').first.fetch('reason'), 'candidate-specific result'
  end

  def test_deleted_source_record_preserves_issue_and_regression_in_blocked_report
    write_reviews(results: [result])
    git('checkout', 'maintenance/1.0')
    git('rm', RECORD)
    deletion = commit('remove the production record')
    report, status = audit
    assert_equal 1, status.exitstatus
    assert_equal 127, report.fetch('fixes').first.dig('source', 'issue')
    assert_equal REGRESSION, first_destination(report).fetch('regression')
    assert_equal deletion, report.fetch('historyErrors').first.fetch('commit')
    assert_includes report.fetch('historyErrors').first.fetch('reason'), RECORD
  end

  def test_source_ref_and_bootstrap_are_required
    git('branch', '-D', 'maintenance/1.0')
    report, status = audit
    assert_equal 2, status.exitstatus
    assert_includes report.fetch('historyErrors').first.fetch('reason'), 'refs/heads/maintenance/1.0'
    registry = JSON.parse(File.read(File.join(@source, REGISTRY)))
    registry.fetch('lines').first['pendingBranchCreation'] = true
    write(REGISTRY, JSON.generate(registry))
    commit('record an incomplete maintenance bootstrap')
    report, status = audit
    assert_equal 2, status.exitstatus
    assert_includes report.fetch('historyErrors').first.fetch('reason'), 'verified branch bootstrap'
  end

  def test_the_next_cut_preserves_an_independent_check_for_new_main
    git('tag', '-a', '1.1.0', @cut, '-m', 'published minor')
    git('branch', 'maintenance/1.2', 'main')
    registry = JSON.parse(File.read(File.join(@source, REGISTRY)))
    stable, minor, development = registry.fetch('lines')
    stable['state'] = 'inactive'
    stable.delete('targetVersion')
    minor.merge!('state' => 'supported', 'publishedVersion' => '1.1.0', 'publishedBuild' => '7', 'targetVersion' => '1.1.1')
    development.merge!('branch' => 'maintenance/1.2', 'state' => 'qualifying', 'startCommit' => git('rev-parse', 'main'))
    registry['lines'] << {line: '1.3', branch: 'main', state: 'development', targetVersion: '1.3.0'}
    write(REGISTRY, JSON.generate(registry))
    File.write(@releases, JSON.generate([
      {tagName: '1.0.0', isDraft: false, isPrerelease: false, isLatest: false},
      {tagName: '1.1.0', isDraft: false, isPrerelease: false, isLatest: true}
    ]))
    config('1.3.0', 9)
    report, status = audit(branch: 'main', version: '1.3.0', commit: commit('second cut'))
    assert_equal 1, status.exitstatus, report
    assert_includes dispositions(report), %w[1.3.0 main blocked]
  end

  def test_documented_review_matches_the_original_obligation
    examples = %w[forward-ports forward-port-audit].map do |name|
      guide = File.read(File.expand_path("../../docs/maintenance/#{name}.md", __dir__))
      JSON.parse(guide.split("```json\n").fetch(1).split("```").first)
    end
    assert_equal examples.first.dig('forward_ports', 0, 'regression'), examples.last.fetch('regression')
  end

  def test_an_unpublished_deadline_below_the_reviewed_target_is_not_a_release
    registry = JSON.parse(File.read(File.join(@source, REGISTRY)))
    registry.fetch('lines').last['targetVersion'] = '1.2.2'
    write(REGISTRY, JSON.generate(registry))
    commit('review a later development target')
    git('checkout', 'maintenance/1.0')
    write('.github/maintenance/1.0/128.json', JSON.generate(line: '1.0', issue: 128, forward_ports: [
      {required_by: '1.2.1', issue: 132, regression: 'An invented earlier target.'}
    ]))
    commit('invalid earlier deadline')
    report, status = audit
    assert_equal 1, status.exitstatus
    assert report.fetch('historyErrors').any? { |error| error['reason'].include?('128.json') }, report
  end

  def test_unrecorded_production_change_and_an_impossible_deadline_are_detected
    git('checkout', 'maintenance/1.0')
    write('UndoKit/HistorySession.swift', 'unrecorded edits')
    unrecorded = commit('no record')
    write('.github/maintenance/1.0/128.json', JSON.generate(line: '1.0', issue: 128, forward_ports: [
      {required_by: '1.1.99', issue: 132, regression: 'An invented deadline.'}
    ]))
    commit('invalid record')
    report, status = audit
    assert_equal 1, status.exitstatus
    errors = report.fetch('historyErrors')
    assert_equal unrecorded, errors.first.fetch('commit')
    assert_includes errors.first.fetch('reason'), 'no added maintenance record'
    assert_includes errors.last.fetch('reason'), '128.json'
    assert_includes errors.last.fetch('reason'), 'exact target version'
  end

  def test_skips_different_candidate_and_unrelated_case_need_fresh_proof
    [
      [result(status: 'skipped'), 'status is "skipped"'],
      [result(commit: @base), 'exact candidate branch, version and commit'],
      [result.merge(case: 'unrelatedCase'), 'reviewed regression, case and destination'],
      [result.merge(reviewedBy: ' Qualification Runner '), 'independent reviewer']
    ].each do |entry, reason|
      # Each generated receipt has its own bytes and path.
      write_reviews(results: [entry])
      report, status = audit
      refute status.success?
      error = report.fetch('historyErrors').first
      assert_includes(error ? error.fetch('reason') : first_destination(report).fetch('reason'), reason)
    end
  end

  def test_a_closed_issue_or_moved_milestone_supplies_no_candidate_result
    [{'state' => 'closed', 'milestone' => '1.1.0'}, {'state' => 'open', 'milestone' => '1.3.0'}].each do |issue|
      proof = result
      path = File.join(@directory, proof.fetch(:evidence).fetch(:path))
      File.write(path, JSON.generate(issue.merge('number' => 130)))
      proof[:evidence][:sha256] = Digest::SHA256.file(path).hexdigest
      write_reviews(results: [proof])
      report, status = audit
      assert_equal 1, status.exitstatus
      assert_equal 'blocked', first_destination(report).fetch('status')
      assert_includes first_destination(report).fetch('reason'), 'candidate, obligation, status, observation, artifact'
    end
  end

  def test_evidence_path_and_digest_must_match_retained_receipt
    entry = result
    outside = Tempfile.new('undokit-outside-receipt')
    outside.write(File.read(File.join(@directory, entry[:evidence][:path])))
    outside.flush
    File.symlink(outside.path, File.join(@directory, 'external.json'))
    [
      [entry.merge(evidence: entry[:evidence].merge(path: '../outside.json')), 'relative retained evidence path'],
      [entry.merge(evidence: entry[:evidence].merge(path: 'external.json')), 'inside the review packet directory'],
      [entry.merge(evidence: entry[:evidence].merge(sha256: '0' * 64)), 'differs from the reviewed digest']
    ].each do |proof, reason|
      write_reviews(results: [proof])
      report, status = audit
      assert_equal 1, status.exitstatus
      assert_includes first_destination(report).fetch('reason'), reason
    end
  ensure
    outside&.close!
  end

  def test_documented_manual_results_and_reviewed_inapplicability_are_supported
    write_reviews(results: [result(kind: 'manual')])
    report, status = audit
    assert status.success?, report
    assert_equal 'manual', first_destination(report).dig('evidence', 'kind')
    write_reviews(results: [result(kind: 'inapplicable', status: 'inapplicable')])
    report, status = audit
    assert status.success?, report
    assert_equal 'inapplicable', first_destination(report).fetch('status')
  end

  def test_a_later_deadline_cannot_erase_the_intervening_qualifying_line
    git('checkout', 'maintenance/1.0')
    record = JSON.parse(File.read(File.join(@source, RECORD)))
    record.fetch('forward_ports').shift
    write(RECORD, JSON.generate(record))
    git('add', RECORD)
    git('commit', '--amend', '--no-edit')
    report, status = audit
    assert_equal 1, status.exitstatus
    assert_equal [%w[1.1.0 maintenance/1.1 blocked], %w[1.2.0 main pending]], dispositions(report)
    assert_includes first_destination(report).fetch('reason'), 'reviewed amendment'
  end

  def test_published_fix_is_attributed_to_verified_patch_tag_and_recheck_binds_tag_object
    git('tag', '-a', '1.0.1', @patch, '-m', 'fixture patch')
    write_registry(published: '1.0.1', target: '1.0.2', build: '6')
    File.write(@releases, JSON.generate([
      {tagName: '1.0.0', isDraft: false, isPrerelease: false, isLatest: false},
      {tagName: '1.0.1', isDraft: false, isPrerelease: false, isLatest: true}
    ]))
    write_reviews(results: [result])
    report, status = audit
    assert status.success?, report
    assert_equal '1.0.1', report.fetch('fixes').first.dig('source', 'publishedIn')
    assert_equal({'version' => '1.0.1', 'tagObject' => git('rev-parse', 'refs/tags/1.0.1'), 'commit' => @patch},
                 report.fetch('releaseTags').last)
    approved = File.join(@directory, 'approved.json')
    File.write(approved, JSON.generate(report))

    git('tag', '-fa', '1.0.1', @patch, '-m', 'replacement tag object')
    recheck, status = audit(approved: approved)
    assert_equal 1, status.exitstatus
    assert_includes recheck.fetch('historyErrors').last.fetch('reason'), 'release tags'
  end

  private

  def git(*arguments)
    output, status = Open3.capture2e('git', '-C', @source, *arguments)
    raise "git #{arguments.join(' ')}: #{output}" unless status.success?

    output.strip
  end

  def config(version, build)
    write('Project.xcconfig', "MARKETING_VERSION = #{version}\nCURRENT_PROJECT_VERSION = #{build}\n")
  end

  def write(path, content)
    absolute = File.join(@source, path)
    FileUtils.mkdir_p(File.dirname(absolute))
    File.write(absolute, content)
  end

  def commit(message)
    git('add', '--all')
    git('commit', '-qm', message)
    git('rev-parse', 'HEAD')
  end

  def write_registry(published: '1.0.0', target: '1.0.1', build: '5')
    write(REGISTRY, JSON.generate(schemaVersion: 1, lines: [
      {line: '1.0', branch: 'maintenance/1.0', state: 'supported', startCommit: @base,
       targetVersion: target, publishedVersion: published, publishedBuild: build},
      {line: '1.1', branch: 'maintenance/1.1', state: 'qualifying', startCommit: @cut, targetVersion: '1.1.0'},
      {line: '1.2', branch: 'main', state: 'development', targetVersion: '1.2.0'}
    ]))
    commit('review release lines')
  end

  def write_reviews(results: [], amendments: [])
    File.write(@reviews, JSON.generate(schemaVersion: 1, results: results, amendments: amendments))
  end

  def result(commit: @cut, status: 'passed', kind: 'test', branch: 'maintenance/1.1', version: '1.1.0', required: '1.1.0')
    receipt = File.join(@directory, "regression-#{version}-#{commit[0, 7]}-#{status}.json")
    obligation = {sourceLine: '1.0', sourceIssue: 127, sourceCommit: @patch, requiredBy: required,
                  regression: REGRESSION, case: 'blockedEditsAfterUnsupportedJournalRecovery'}
    File.write(receipt, JSON.generate(schemaVersion: 1, obligation: obligation,
      candidate: {branch: branch, version: version, commit: commit}, status: status,
      observation: 'Both discard and reconciliation refused ordinary edits with unchanged state and receipts.',
      artifact: 'https://example.invalid/retained-test-output'))
    obligation.merge(candidateVersion: version, kind: kind,
     mapping: 'Renamed test blockedEditsAfterUnsupportedJournalRecovery checks both recovery entry points and receipt invariants.',
     submittedBy: 'Qualification runner', reviewedBy: 'Independent qualification reviewer',
     review: 'https://example.invalid/review', evidence: {path: File.basename(receipt), sha256: Digest::SHA256.file(receipt).hexdigest})
  end

  def audit(branch: 'maintenance/1.1', version: '1.1.0', commit: @cut, approved: nil)
    command = approved ? ['recheck', '--approved-report', approved] : ['audit']
    output, error, status = Open3.capture3(RbConfig.ruby, CLI, *command,
      '--root', @source, '--branch', branch, '--version', version, '--commit', commit,
      '--releases', @releases, '--reviews', @reviews, '--ref-prefix', 'refs/heads')
    assert_empty error if status.success?
    report = JSON.parse(output) unless output.empty?
    [report || error, status]
  end

  def first_destination(report)
    report.fetch('fixes').first.fetch('destinations').first
  end

  def dispositions(report)
    report.fetch('fixes').first.fetch('destinations').map do |destination|
      destination.values_at('requiredBy', 'branch', 'status')
    end
  end
end
