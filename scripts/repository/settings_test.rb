# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'digest'
require 'fileutils'
require 'json'
require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'tmpdir'

class RepositorySettingsTest < Minitest::Test
  CLI = File.expand_path('settings.rb', __dir__)
  ROOT = File.expand_path('../..', __dir__)
  REPOSITORY = 'Folio-Suite/UndoKit'.freeze
  REPO_PATH = "repos/#{REPOSITORY}".freeze

  def setup
    @checkout = Dir.mktmpdir('repository-settings-')
    FileUtils.mkdir_p(File.join(@checkout, '.github/repository'))
    %w[labels milestones settings release-lines].each do |name|
      FileUtils.cp(File.join(ROOT, ".github/repository/#{name}.json"), config_path(name))
    end
    @fixture = File.join(@checkout, 'fixture.json')
    @log = File.join(@checkout, 'requests.jsonl')
    git('init', '-q')
    git('remote', 'add', 'origin', "https://github.com/#{REPOSITORY}.git")
    install_fake_gh
    lines = JSON.parse(File.read(config_path('release-lines'))).fetch('lines')
    branches = lines.select { |line| line['targetVersion'] }.map { |line| line.fetch('branch') }
    @run_branches = branches.sort_by { |branch| [branch == 'main' ? 0 : 1, branch] }
                            .each_with_index.to_h { |branch, index| [(101 + index).to_s, branch] }
    write_state(
      'repository' => { 'id' => 123, 'full_name' => REPOSITORY, 'permissions' => { 'admin' => true } },
      'fork' => { 'approval_policy' => 'first_time_contributors' },
      'org_fork' => { 'approval_policy' => 'first_time_contributors_new_to_github' },
      'rulesets' => [], 'inherited_rulesets' => [],
      'labels' => [{ 'id' => 100, 'name' => 'unrelated', 'color' => 'cbbaaa', 'description' => 'Keep me' }] +
        JSON.parse(File.read(config_path('labels'))).fetch('labels').each_with_index.map do |label, index|
          label.merge('id' => index + 101, 'color' => label.fetch('color').downcase)
        end,
      'run_branches' => @run_branches,
      'milestones' => existing_milestones
    )
  end

  def teardown
    FileUtils.remove_entry(@checkout)
  end

  def test_preview_contains_exact_updates_across_pages_and_omits_unmanaged_items
    edit_state do |state|
      state['labels'].find { |label| label['name'] == 'bug' }.merge!(
        'color' => '000000', 'description' => 'Old description'
      )
    end

    result = preview
    assert_equal REPOSITORY, result.fetch('repository').fetch('name')
    changes = result.fetch('changes')
    bug = changes.find { |change| change['kind'] == 'label' && change['key'] == 'bug' }
    assert_equal({ 'name' => 'bug', 'color' => '000000', 'description' => 'Old description' }, bug.fetch('old'))
    assert_equal({ 'name' => 'bug', 'color' => 'd73a4a', 'description' => "Something isn't working" }, bug.fetch('new'))
    assert_empty changes.select { |change| %w[unrelated 1.0.0].include?(change['key']) }
    assert_empty mutations
  end

  def test_partial_apply_can_be_reviewed_and_retried_without_repeating_successful_writes
    edit_state do |state|
      state['labels'].find { |label| label['name'] == 'bug' }['color'] = '000000'
      state['fail_once'] = 'POST repos/Folio-Suite/UndoKit/milestones'
    end
    review = save_preview

    _, stderr, status = cli('apply', '--plan', review)
    refute status.success?
    assert_match(/HTTP 429/, stderr)
    assert_match(/review.*preview/i, stderr)

    _, stderr, status = cli('apply', '--plan', review)
    refute status.success?
    assert_match(/stale/i, stderr)

    review = save_preview
    stdout, stderr, status = cli('apply', '--plan', review)
    assert status.success?, stderr
    assert_empty JSON.parse(stdout).fetch('changes')
    assert_empty preview.fetch('changes')
    assert_equal ['PATCH', 'POST', 'POST'], mutations.map { |request| request['method'] }
    assert_equal 'Released', state.fetch('milestones').find { |entry| entry['title'] == '1.0.0' }.fetch('description')
  end

  def test_inherited_controls_are_reported_and_cannot_be_overwritten
    edit_state do |state|
      state['immutable'] = { 'enabled' => true, 'enforced_by_owner' => true }
      state['inherited_rulesets'] << {
        'id' => 111, 'name' => 'Organization Protection', 'source_type' => 'Organization',
        'source' => 'Folio-Suite', 'enforcement' => 'active'
      }
    end

    result = preview('--activate', 'immutable-releases')
    assert_empty result.fetch('changes')
    inherited = result.fetch('inherited')
    assert_equal 'Organization Protection', inherited.fetch('rulesets').first.fetch('name')
    assert_equal 'first_time_contributors_new_to_github', inherited.fetch('forkApprovalPolicy')
    assert_equal true, inherited.fetch('immutableReleasesEnforcedByOwner')
    assert_empty mutations
  end

  def test_disabled_immutable_releases_can_be_reported_explicitly
    edit_state { |s| s['immutable'] = { 'enabled' => false, 'enforced_by_owner' => false } }
    plan = preview('--activate', 'immutable-releases')
    assert_equal({ 'enabled' => false }, plan.fetch('changes').first.fetch('old'))
    refute_empty plan.fetch('blockers')
    assert_empty mutations
  end

  def test_branch_enforcement_requires_passing_ci_on_all_planned_branches
    result = preview('--activate', 'branch-rules')
    assert_equal ['branch-rules'], result.fetch('changes').map { |entry| entry['kind'] }
    targets = @run_branches.values.join(' and ')
    assert_includes result.fetch('blockers'), "Supply passing UndoKit CI PR runs for #{targets} before activating branch rules."

    _, stderr, status = cli('apply', '--plan', save_preview('--activate', 'branch-rules'))
    refute status.success?
    assert_match(/Prerequisites block apply/i, stderr)
    assert_empty mutations
  end

  def test_immutable_releases_require_a_verified_five_asset_rehearsal
    result = preview('--activate', 'immutable-releases')
    assert_equal ['immutable-releases'], result.fetch('changes').map { |entry| entry['kind'] }
    assert_match(/five.*asset.*rehearsal/i, result.fetch('blockers').join(' '))

    _, stderr, status = cli('apply', '--plan', save_preview('--activate', 'immutable-releases'))
    refute status.success?
    assert_match(/Prerequisites block apply/i, stderr)
    assert_empty mutations
  end

  def test_current_simulated_downloads_are_accepted_only_with_the_recovery_checks
    report = draft_rehearsal
    file = File.join(@checkout, 'UndoKit-1.2.3-qualification.json')
    qualification = JSON.parse(File.read(file))
    candidate = qualification.slice('releaseVersion', 'frameworkBuildNumber', 'archiveSHA256', 'manifestSHA256')
    require_relative '../release/qualification-policy'
    checks = QualificationPolicy.checks('recovery-patch')
    checks.each { |check| check['status'] = 'passed' if check['required'] }
    current = qualification.slice('schemaVersion', 'mode', 'result').merge(
      'candidate' => candidate, 'profile' => 'recovery-patch', 'readyForApproval' => true, 'checks' => checks
    )
    arguments = ['preview', '--activate', 'immutable-releases', '--draft-readiness', report]
    [current, current.merge('mode' => 'real'), current.merge('checks' => checks.reject { |c| c['check'] == 'recovery-refusal' }),
     current.merge('candidate' => candidate.merge('manifestSHA256' => 'a' * 64))].each_with_index do |sample, index|
      File.write(file, JSON.generate(sample))
      record = JSON.parse(File.read(report))
      record['assets'][File.basename(file)] = Digest::SHA256.file(file).hexdigest
      File.write(report, JSON.generate(record))
      stdout, error, status = cli(*arguments)
      assert_equal index.zero? ? 0 : 2, status.exitstatus, error
      assert_empty JSON.parse(stdout).fetch('blockers') if index.zero?
    end
    assert_empty mutations
  end

  def test_branch_activation_requires_evidence_for_each_planned_branch
    missing = @run_branches.values.last
    plan = preview(*branch_arguments[0...-2])
    assert_includes plan.fetch('blockers').join, missing
    assert_empty mutations
  end

  def test_branch_activation_reads_back_the_exact_rules_without_other_writes
    arguments = branch_arguments
    result = preview(*arguments)
    assert_equal @run_branches.values.map { |branch| [branch] }, result.fetch('prerequisites').map { |run| run.fetch('branches') }
    expected = result.fetch('changes').first.fetch('new')
    assert_equal [], expected.fetch('bypass_actors')
    assert_equal %w[refs/heads/main refs/heads/maintenance/*], expected.dig('conditions', 'ref_name', 'include')
    rules = expected.fetch('rules').to_h { |rule| [rule.fetch('type'), rule['parameters']] }
    assert_equal %w[deletion non_fast_forward pull_request required_status_checks], rules.keys.sort
    assert_equal 0, rules.dig('pull_request', 'required_approving_review_count')
    assert_equal true, rules.dig('pull_request', 'required_review_thread_resolution')
    assert_equal true, rules.dig('required_status_checks', 'strict_required_status_checks_policy')
    assert_equal ['UndoKit CI'], rules.dig('required_status_checks', 'required_status_checks').map { |check| check['context'] }

    assert_applied(save_preview(*arguments))
    assert_empty preview(*arguments).fetch('changes')
    assert_equal ['POST repos/Folio-Suite/UndoKit/rulesets'], mutation_endpoints
  end

  def test_branch_update_cannot_remove_an_unmanaged_required_check
    arguments = branch_arguments
    current = JSON.parse(File.read(config_path('settings'))).fetch('branchRuleset')
    rule = current.fetch('rules').find { |item| item['type'] == 'required_status_checks' }
    rule.dig('parameters', 'required_status_checks') << { 'context' => 'External audit' }
    edit_state do |state|
      state['rulesets'] << current.merge('id' => 201, 'source' => REPOSITORY, 'source_type' => 'Repository')
    end
    _, stderr, status = cli('apply', '--plan', save_preview(*arguments))
    refute status.success?
    assert_match(/unmanaged controls/, stderr)
    assert_empty mutations
  end

  def test_default_extra_review_does_not_trigger_a_rewrite_at_zero_approvals
    current = JSON.parse(File.read(config_path('settings'))).fetch('branchRuleset')
    parameters = current.fetch('rules').find { |r| r['type'] == 'pull_request' }.fetch('parameters')
    parameters['require_extra_approval_for_unattributed_changes'] = true
    edit_state do |state|
      state['rulesets'] << current.merge('id' => 201, 'source' => REPOSITORY, 'source_type' => 'Repository')
    end
    assert_empty preview('--activate', 'branch-rules').fetch('changes')
    parameters['required_approving_review_count'] = 1
    edit_state { |s| s['rulesets'].first['rules'] = current.fetch('rules') }
    plan = preview(*branch_arguments)
    assert_match(/unmanaged controls/, plan.fetch('blockers').join)
    assert_empty mutations
  end

  def test_updated_pr_cannot_reuse_a_successful_run_from_its_previous_head
    arguments = branch_arguments
    edit_state { |state| state['pr_head'] = 'b' * 40 }
    refute_empty preview(*arguments).fetch('blockers')
    assert_empty mutations
  end

  def test_activation_rejects_a_stale_gate_job_or_check
    %w[job_head check_head job_attempt job_run].each do |key|
      edit_state do |state|
        state['stale'] = {key => key.end_with?('head') ? 'b' * 40 : 3}
      end
      _, error, status = cli('preview', *branch_arguments)
      refute status.success?, key
      assert_match(/CI run 101/, error)
      assert_empty mutations
    end
  end

  def test_after_merge_only_one_exact_pr_can_recover_a_missing_run_association
    arguments = branch_arguments
    pr = { 'number' => 42, 'merged_at' => '2026-12-13T05:16:23Z',
           'head' => { 'sha' => 'a' * 40, 'ref' => 'codex/topic', 'repo' => { 'id' => 123 } },
           'base' => { 'ref' => 'main', 'repo' => { 'id' => 123 } } }
    edit_state { |state| state['commit_prs'] = [pr] }
    assert_empty preview(*arguments).fetch('blockers')
    [[pr, pr.merge('number' => 43)], [pr.merge('number' => 62)], [pr.merge('merged_at' => nil)],
     [pr.merge('head' => pr['head'].merge('sha' => 'b' * 40))],
     [pr.merge('head' => pr['head'].merge('repo' => { 'id' => 999 }))]].each do |matches|
      edit_state { |state| state['commit_prs'] = matches }
      refute_empty preview(*arguments).fetch('blockers')
    end
    assert_empty mutations
  end

  def test_fork_approval_activation_changes_only_the_repository_policy
    arguments = %w[--activate fork-approvals]
    assert_applied(save_preview(*arguments))

    result = preview(*arguments)
    assert_empty result.fetch('changes')
    assert_equal 'first_time_contributors_new_to_github', result.dig('inherited', 'forkApprovalPolicy')
    assert_equal 'all_external_contributors', result.dig('controls', 'fork-approvals', 'old', 'approval_policy')
    assert_equal ['PUT repos/Folio-Suite/UndoKit/actions/permissions/fork-pr-contributor-approval'], mutation_endpoints
  end

  def test_only_a_fresh_organization_page_read_can_replace_an_organization_403
    edit_state { |s| s['org_error'] = 403 }
    _, error, status = cli('preview')
    assert_equal 2, status.exitstatus
    assert_match(/403/, error)
    page = %w[--observed-org-policy first_time_contributors]
    plan = preview(*page)
    assert_equal 'first_time_contributors', plan.dig('inherited', 'forkApprovalPolicy')
    assert_equal 'organization-page', plan.dig('inherited', 'forkApprovalSource')
    review = save_preview(*page)
    [[], %w[--observed-org-policy all_external_contributors]].each do |args|
      _, _, status = cli('apply', '--plan', review, *args)
      assert_equal 2, status.exitstatus
    end
    assert_empty mutations
    _, error, status = cli('apply', '--plan', review, *page)
    assert status.success?, error
    assert_equal ['POST repos/Folio-Suite/UndoKit/milestones'], mutation_endpoints
  end

  def test_manual_observation_cannot_mask_a_conflict_or_a_failed_repository_read
    page = %w[--observed-org-policy first_time_contributors]
    [nil, 404, 429, 500].each do |code|
      edit_state { |s| s['org_error'] = code }
      _, error, status = cli('preview', *page)
      assert_equal 2, status.exitstatus
      assert_match(code ? /HTTP #{code}/ : /disagree/, error)
    end
    edit_state do |s|
      s['org_error'] = 403
      s['fork'] = {}
    end
    _, _, status = cli('preview', *page)
    assert_equal 2, status.exitstatus
    assert_empty mutations
  end

  def test_draft_rehearsal_assets_are_rechecked_before_readback_of_immutable_activation
    report = draft_rehearsal
    arguments = ['--activate', 'immutable-releases', '--draft-readiness', report]
    review = save_preview(*arguments)
    documentation = File.join(@checkout, 'UndoKit-1.2.3-documentation.tar.gz')
    original = File.binread(documentation)
    File.binwrite(documentation, 'Changed after review')

    _, stderr, status = cli('apply', '--plan', review)
    refute status.success?
    assert_match(/asset changed or is missing/i, stderr)
    assert_empty mutations
    File.binwrite(documentation, original)

    assert_applied(review)
    assert_empty preview(*arguments).fetch('changes')
    assert_equal ['PUT repos/Folio-Suite/UndoKit/immutable-releases'], mutation_endpoints
  end

  def test_draft_rehearsal_rejects_plaintext_in_place_of_the_framework_zip
    report = draft_rehearsal(framework: 'Not a ZIP')
    assert_invalid_rehearsal(report, /framework ZIP/i)
  end

  def test_draft_rehearsal_rejects_plaintext_in_place_of_the_documentation_archive
    report = draft_rehearsal(documentation: 'Not a compressed tar archive')
    assert_invalid_rehearsal(report, /documentation archive/i)
  end

  def test_draft_rehearsal_rejects_empty_or_different_candidate_qualification
    variants = [
      {},
      { 'releaseVersion' => '1.2.4' },
      { 'frameworkBuildNumber' => '10' },
      { 'archiveSHA256' => 'a' * 64 }
    ]
    variants.each do |qualification|
      report = draft_rehearsal(qualification: qualification)
      assert_invalid_rehearsal(report, /simulated qualification/i)
    end
  end

  def test_unknown_permissions_fail_before_interpreting_an_immutable_404
    edit_state { |state| state.fetch('repository').delete('permissions') }

    _, stderr, status = cli('check')
    refute status.success?
    assert_match(/Cannot verify repository administration permissions/i, stderr)
    assert_empty requests.select { |request| request['endpoint'].end_with?('/immutable-releases') }
  end

  def test_origin_and_api_repository_identity_must_both_match_undokit
    git('remote', 'set-url', 'origin', 'https://github.com/someone/UndoKit.git')
    _, stderr, status = cli('preview')
    refute status.success?
    assert_match(/expected GitHub repository Folio-Suite\/UndoKit as origin/i, stderr)
    assert_empty requests

    git('remote', 'set-url', 'origin', "git@github.com:#{REPOSITORY}.git")
    edit_state { |state| state.fetch('repository')['full_name'] = 'someone/UndoKit' }
    _, stderr, status = cli('preview')
    refute status.success?
    assert_match(/did not verify repository Folio-Suite\/UndoKit/i, stderr)
    assert_empty mutations
  end

  def test_apply_rejects_an_edit_to_delete_an_unmanaged_label
    review = save_preview
    plan = JSON.parse(File.read(review))
    plan.fetch('changes') << { 'kind' => 'label', 'key' => 'unrelated', 'targetID' => 100, 'new' => nil }
    File.write(review, JSON.generate(plan))

    _, stderr, status = cli('apply', '--plan', review)
    refute status.success?
    assert_match(/stale/, stderr)
    assert_empty mutations
  end

  def test_apply_rechecks_the_reviewed_configuration_bytes
    review = save_preview
    File.open(config_path('labels'), 'a') { |file| file.puts }

    _, stderr, status = cli('apply', '--plan', review)
    refute status.success?
    assert_match(/stale/, stderr)
    assert_empty mutations
  end

  def test_github_actions_invocation_fails_before_contacting_github
    _, stderr, status = cli('preview', env: { 'GITHUB_ACTIONS' => 'true' })
    refute status.success?
    assert_match(/outside GitHub Actions/, stderr)
    assert_empty requests
  end

  private

  def branch_arguments
    %w[--activate branch-rules] + @run_branches.keys.flat_map { |id| ['--ci-run', id] }
  end

  # Leave exactly one open target missing for the retry and policy tests.
  def existing_milestones
    planned = JSON.parse(File.read(config_path('milestones'))).fetch('milestones')
    existing = planned.select { |item| item['state'] == 'open' }.drop(1).each_with_index.map do |item, index|
      item.merge('number' => 101 + index, 'due_on' => '2027-01-01T00:00:00Z')
    end
    existing << { 'number' => 100, 'title' => '1.0.0', 'description' => 'Released', 'state' => 'closed' }
  end

  def config_path(name)
    File.join(@checkout, '.github/repository', "#{name}.json")
  end

  def git(*arguments)
    _, stderr, status = Open3.capture3('git', *arguments, chdir: @checkout)
    assert status.success?, stderr
  end

  def cli(*arguments, env: {})
    command_env = {
      'PATH' => "#{@checkout}#{File::PATH_SEPARATOR}#{ENV.fetch('PATH')}",
      'GITHUB_ACTIONS' => nil,
      'GH_TOKEN' => nil,
      'GITHUB_TOKEN' => nil,
      'GH_ENTERPRISE_TOKEN' => nil,
      'FIXTURE' => @fixture,
      'REQUEST_LOG' => @log
    }.merge(env)
    Open3.capture3(command_env, RbConfig.ruby, CLI, *arguments, chdir: @checkout)
  end

  def preview(*arguments)
    stdout, stderr, status = cli('preview', *arguments)
    assert status.success?, stderr
    JSON.parse(stdout)
  end

  def save_preview(*arguments)
    path = File.join(@checkout, 'reviewed-plan.json')
    File.write(path, JSON.generate(preview(*arguments)))
    path
  end

  def assert_applied(review)
    stdout, stderr, status = cli('apply', '--plan', review)
    assert status.success?, stderr
    assert_empty JSON.parse(stdout).fetch('changes')
  end

  def assert_invalid_rehearsal(report, message)
    _, stderr, status = cli('preview', '--activate', 'immutable-releases', '--draft-readiness', report)
    refute status.success?
    assert_match message, stderr
    assert_empty mutations
  end

  def archive_fixtures
    directory = File.join(@checkout, 'asset-fixtures')
    %w[UndoKit.xcframework archive site].each { |path| FileUtils.mkdir_p(File.join(directory, path)) }
    File.write(File.join(directory, 'UndoKit.xcframework/Info.plist'), '<plist><dict/></plist>')
    File.write(File.join(directory, 'archive/archive-data'), 'docc fixture')
    File.write(File.join(directory, 'site/index.html'), '<html><body>site</body></html>')
    %w[producer.json manifest.json].each { |path| File.write(File.join(directory, path), '{"schemaVersion":1}') }
    [
      %w[zip -qr framework.zip UndoKit.xcframework],
      %w[tar -czf documentation.tar.gz archive site producer.json manifest.json]
    ].each do |command|
      output, status = Open3.capture2e(*command, chdir: directory)
      assert status.success?, output
    end
    %w[framework.zip documentation.tar.gz].map { |name| File.binread(File.join(directory, name)) }
  end

  def draft_rehearsal(framework: nil, documentation: nil, qualification: nil)
    archive = 'UndoKit-1.2.3-build9.xcframework.zip'
    fixture_zip, fixture_tar = archive_fixtures
    framework ||= fixture_zip
    archive_sha = Digest::SHA256.hexdigest(framework)
    manifest = JSON.generate(
      'releaseVersion' => '1.2.3', 'frameworkBuildNumber' => '9', 'archivePath' => archive, 'archiveSHA256' => archive_sha
    )
    simulated = {
      'schemaVersion' => 1, 'mode' => 'simulated', 'result' => 'passed',
      'releaseVersion' => '1.2.3', 'frameworkBuildNumber' => '9', 'archiveSHA256' => archive_sha,
      'manifestSHA256' => Digest::SHA256.hexdigest(manifest),
      'checks' => { 'verify complete draft assets' => 'passed' }
    }
    simulated = qualification == {} ? {} : simulated.merge(qualification || {})
    assets = {
      archive => framework,
      'SHA256SUMS' => "#{archive_sha}  #{archive}\n",
      'UndoKit-1.2.3-manifest.json' => manifest,
      'UndoKit-1.2.3-documentation.tar.gz' => documentation || fixture_tar,
      'UndoKit-1.2.3-qualification.json' => JSON.generate(simulated)
    }
    assets.each { |name, contents| File.binwrite(File.join(@checkout, name), contents) }
    report = File.join(@checkout, 'rehearsal.json')
    File.write(report, JSON.generate(
      'schemaVersion' => 1, 'repository' => REPOSITORY, 'version' => '1.2.3', 'buildNumber' => '9',
      'draftVerification' => 'passed', 'publicationSimulated' => true,
      'assets' => assets.transform_values { |contents| Digest::SHA256.hexdigest(contents) }
    ))
    report
  end

  def state
    JSON.parse(File.read(@fixture))
  end

  def write_state(value)
    File.write(@fixture, JSON.generate(value))
  end

  def edit_state
    value = state
    yield value
    write_state(value)
  end

  def requests
    return [] unless File.exist?(@log)

    File.readlines(@log).map { |line| JSON.parse(line) }
  end

  def mutations
    requests.reject { |request| request['method'] == 'GET' }
  end

  def mutation_endpoints
    mutations.map { |request| request.values_at('method', 'endpoint').join(' ') }
  end

  def install_fake_gh
    path = File.join(@checkout, 'gh')
    File.write(path, "#!#{RbConfig.ruby}\n" + <<~'RUBY')
      require 'json'

      path = ENV.fetch('FIXTURE')
      state = JSON.parse(File.read(path))
      method = ARGV[ARGV.index('--method') + 1]
      endpoint = ARGV.find { |argument| argument.start_with?('repos/', 'orgs/') }
      request = { 'method' => method, 'endpoint' => endpoint }
      File.open(ENV.fetch('REQUEST_LOG'), 'a') { |file| file.puts(JSON.generate(request)) }

      if state['fail_once'] == "#{method} #{endpoint}"
        state.delete('fail_once')
        File.write(path, JSON.generate(state))
        abort 'gh: API rate limit exceeded (HTTP 429)'
      end

      if method != 'GET'
        input = STDIN.read
        body = JSON.parse(input) unless input.empty?
        case [method, endpoint]
        when ['PATCH', 'repos/Folio-Suite/UndoKit/labels/bug']
          abort 'unexpected label fields' unless body.keys.sort == %w[color description new_name]
          label = state.fetch('labels').find { |item| item['name'] == 'bug' }
          label.merge!(body.reject { |key| key == 'new_name' }).merge!('name' => body.fetch('new_name'))
          value = label
        when ['POST', 'repos/Folio-Suite/UndoKit/milestones']
          value = body.merge('number' => state.fetch('milestones').map { |item| item.fetch('number') }.max + 1)
          state.fetch('milestones') << value
        when ['POST', 'repos/Folio-Suite/UndoKit/rulesets']
          value = body.merge('id' => 201, 'source' => 'Folio-Suite/UndoKit', 'source_type' => 'Repository')
          state.fetch('rulesets') << value
        when ['PUT', 'repos/Folio-Suite/UndoKit/actions/permissions/fork-pr-contributor-approval']
          state['fork'] = body
        when ['PUT', 'repos/Folio-Suite/UndoKit/immutable-releases']
          abort 'No immutable release payload expected' if body
          state['immutable'] = { 'enabled' => true, 'enforced_by_owner' => false }
        else
          abort "unexpected mutation #{method} #{endpoint}"
        end
        File.write(path, JSON.generate(state))
        puts JSON.generate(value)
        exit
      end

      value = case endpoint
      when 'repos/Folio-Suite/UndoKit' then state.fetch('repository')
      when 'repos/Folio-Suite/UndoKit/labels?per_page=100' then state.fetch('labels').map { |item| [item] }
      when 'repos/Folio-Suite/UndoKit/milestones?state=all&per_page=100' then [state.fetch('milestones')]
      when 'repos/Folio-Suite/UndoKit/rulesets?includes_parents=false&per_page=100' then [state.fetch('rulesets')]
      when 'repos/Folio-Suite/UndoKit/rulesets?includes_parents=true&per_page=100'
        [state.fetch('rulesets'), state.fetch('inherited_rulesets')]
      when 'repos/Folio-Suite/UndoKit/rulesets/111?includes_parents=true'
        state.fetch('inherited_rulesets').first.merge('target' => 'branch', 'conditions' => {}, 'rules' => [])
      when 'repos/Folio-Suite/UndoKit/rulesets/201?includes_parents=false' then state.fetch('rulesets').first
      when 'repos/Folio-Suite/UndoKit/actions/permissions/fork-pr-contributor-approval' then state.fetch('fork')
      when 'orgs/Folio-Suite/actions/permissions/fork-pr-contributor-approval'
        abort "gh: read failed (HTTP #{state['org_error']})" if state['org_error']
        state.fetch('org_fork')
      when 'repos/Folio-Suite/UndoKit/immutable-releases'
        state['immutable'] || abort('gh: Not Found (HTTP 404)')
      when %r{\Arepos/Folio-Suite/UndoKit/actions/runs/(\d+)\z}
        run = Regexp.last_match(1).to_i
        branch = state.fetch('run_branches').fetch(run.to_s)
        prs = [{ 'number' => 42, 'base' => { 'ref' => branch, 'repo' => { 'id' => 123 } },
                 'head' => { 'ref' => 'codex/topic', 'repo' => { 'id' => 123 },
                             'sha' => state.fetch('pr_head', 'a' * 40) } }]
        prs = [] if run == 101 && state.key?('commit_prs')
        { 'id' => run, 'repository' => { 'id' => 123 }, 'path' => '.github/workflows/ci.yml@refs/pull/42/merge',
          'event' => 'pull_request', 'status' => 'completed', 'conclusion' => 'success', 'run_attempt' => 1,
          'head_sha' => 'a' * 40, 'head_branch' => 'codex/topic', 'head_repository' => { 'id' => 123 },
          'pull_requests' => prs }
      when %r{\Arepos/Folio-Suite/UndoKit/commits/a{40}/pulls\?per_page=100\z}
        [state.fetch('commit_prs')]
      when %r{\Arepos/Folio-Suite/UndoKit/actions/runs/(\d+)/attempts/1/jobs\?per_page=100\z}
        run = Regexp.last_match(1).to_i
        state.fetch('run_branches').fetch(run.to_s)
        stale = state.fetch('stale', {})
        [{ 'jobs' => [{ 'name' => 'Early job', 'status' => 'completed', 'conclusion' => 'success' }] },
         { 'jobs' => [{ 'name' => 'UndoKit CI', 'status' => 'completed', 'conclusion' => 'success',
                        'run_id' => stale.fetch('job_run', run), 'run_attempt' => stale.fetch('job_attempt', 1),
                        'head_sha' => stale.fetch('job_head', 'a' * 40),
                        'check_run_url' => "https://api.github.com/repos/Folio-Suite/UndoKit/check-runs/#{run + 200}" }] }]
      when %r{\Arepos/Folio-Suite/UndoKit/check-runs/(\d+)\z}
        state.fetch('run_branches').fetch((Regexp.last_match(1).to_i - 200).to_s)
        { 'name' => 'UndoKit CI', 'app' => { 'id' => 15368, 'slug' => 'github-actions' },
          'head_sha' => state.fetch('stale', {}).fetch('check_head', 'a' * 40),
          'status' => 'completed', 'conclusion' => 'success' }
      else
        abort "unexpected endpoint #{endpoint}"
      end
      if endpoint.include?('per_page=') && !%w[--paginate --slurp].all? { |flag| ARGV.include?(flag) }
        abort 'pagination is required'
      end
      puts JSON.generate(value)
    RUBY
    FileUtils.chmod(0o755, path)
  end
end
