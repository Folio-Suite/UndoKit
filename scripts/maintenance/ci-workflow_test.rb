# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'yaml'
require 'json'
require 'tmpdir'
require 'fileutils'
require 'open3'
require 'minitest/autorun'

class WorkflowTest < Minitest::Test
  WORKFLOW = YAML.load_file(File.expand_path('../../.github/workflows/ci.yml', __dir__))
  EVENTS = WORKFLOW['on'] || WORKFLOW[true]

  def test_merge_and_topic_pushes_do_not_repeat_pr_checks
    assert_equal %w[pull_request workflow_dispatch], EVENTS.keys.sort
    assert_equal({ 'branches' => %w[main maintenance/*] }, EVENTS['pull_request'])
    assert EVENTS.dig('workflow_dispatch', 'inputs', 'candidate', 'required')
  end

  def test_protected_branches_and_required_result_match_the_workflow
    settings = JSON.parse(File.read(File.expand_path('../../.github/repository/settings.json', __dir__)))
    ruleset = settings.fetch('branchRuleset')
    refs = EVENTS.dig('pull_request', 'branches').map { |branch| "refs/heads/#{branch}" }
    assert_equal refs.sort, ruleset.dig('conditions', 'ref_name', 'include').sort
    assert_empty ruleset.dig('conditions', 'ref_name', 'exclude')
    rule = ruleset.fetch('rules').find { |item| item['type'] == 'required_status_checks' }
    assert_equal [{ 'context' => WORKFLOW.dig('jobs', 'gate', 'name'), 'integration_id' => 15368 }],
                 rule.dig('parameters', 'required_status_checks')
    assert_equal 'all_external_contributors', settings.dig('forkApprovals', 'approval_policy')
  end

  def test_lightweight_jobs_stay_on_linux_and_documentation_builds_require_dispatch
    jobs = WORKFLOW.fetch('jobs')
    assert_equal %w[classify gate prose records], jobs.select { |_, job| job['runs-on'].start_with?('ubuntu-') }.keys.sort
    %w[maintenance package ios].each do |name|
      assert_equal "needs.classify.outputs.mode == 'full'", jobs.dig(name, 'if')
    end
    assert_equal "startsWith(github.base_ref || github.ref_name, 'maintenance/')", jobs.dig('records', 'if')
    %w[docc guides].each do |name|
      assert_equal "github.event_name == 'workflow_dispatch'", jobs.dig(name, 'if')
    end
  end

  def test_mac_jobs_select_the_latest_production_xcode_in_the_job
    documentation = YAML.load_file(File.expand_path('../../.github/workflows/documentation.yml', __dir__))
    [WORKFLOW, documentation].each do |workflow|
      refute workflow.fetch('env', {}).key?('DEVELOPER_DIR')
      workflow.fetch('jobs').each_value do |job|
        next unless job.fetch('runs-on').start_with?('xcode-', 'macos-')
        commands = job.fetch('steps').map { |step| step['run'] }.compact
        selection = commands.index { |cmd| cmd.include?('scripts/check-toolchain.rb --github') }
        refute_nil selection
        refute commands.take(selection).any? { |cmd| cmd.match?(/xcodebuild|xcrun|swift |scripts\//) }
      end
    end
  end

  def test_one_unconditional_decision_covers_every_job
    jobs = WORKFLOW.fetch('jobs')
    gate = jobs.fetch('gate')
    assert_equal 'UndoKit CI', gate.fetch('name')
    assert_equal 'always()', gate.fetch('if')
    assert_equal (jobs.keys - ['gate']).sort, gate.fetch('needs').sort
    assert_equal %w[Debug Release], jobs.dig('package', 'strategy', 'matrix', 'configuration')
    assert_equal 'read', WORKFLOW.dig('permissions', 'contents')
    ([WORKFLOW] + jobs.values).each do |scope|
      assert_empty scope.fetch('permissions', {}).values - ['read']
    end
  end

  def test_full_ci_exercises_simulator_failures_and_post_publication_recovery_without_credentials
    steps = WORKFLOW.dig('jobs', 'maintenance', 'steps')
    commands = steps.flat_map { |step| step.fetch('run', '').lines.map(&:strip) }
    %w[test-native-consumer.rb release/public-install_test.rb release/website-handoff_test.rb].each do |file|
      assert_includes commands, "ruby scripts/#{file}"
    end
    WORKFLOW.fetch('jobs').each_value do |job|
      job.fetch('steps').each do |step|
        next unless step.fetch('uses', '').start_with?('actions/checkout@')

        assert_equal false, step.dig('with', 'persist-credentials')
      end
    end
    refute_match(/\bsecrets[.\[]/, WORKFLOW.to_s)
  end

  def test_main_consumers_cover_each_configuration_and_platform_once
    jobs = WORKFLOW.fetch('jobs')
    maintenance = jobs.dig('maintenance', 'steps')
    packages = jobs.dig('package', 'steps')
    main_only = "${{ !startsWith(github.base_ref || github.ref_name, 'maintenance/') }}"
    [maintenance, packages].each do |steps|
      consumers = steps.select { |step| step['run'].to_s.include?('scripts/check-consumer.sh') }
      assert_equal 1, consumers.length
      assert_equal main_only, consumers.first['if']
      refute consumers.first['continue-on-error']
    end

    # Both jobs must validate the plugin before a native build can skip the prompt.
    lint = maintenance.index { |step| step['run'] == 'ruby scripts/maintenance/check.rb' }
    mac = maintenance.index { |step| step['run'].to_s.include?('scripts/check-consumer.sh') }
    assert_operator lint, :<, mac
    assert_equal 'scripts/check-consumer.sh --route both --platform macos --configuration Release',
                 maintenance[mac]['run']

    consumer = packages.find { |step| step['run'].to_s.include?('scripts/check-consumer.sh') }
    assert_equal '${{ matrix.configuration }}', consumer.dig('env', 'CONFIGURATION')
    assert_equal '1', consumer.dig('env', 'UNDOKIT_PREBOOT_SIMULATOR')
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, 'scripts'))
      script = File.join(dir, 'scripts/check-consumer.sh')
      File.write(script, "#!/bin/bash\necho \"$@\"\nexit 42\n")
      File.chmod(0o755, script)
      { 'Debug' => 'both', 'Release' => 'ios-simulator' }.each do |config, platform|
        out, status = Open3.capture2e({ 'CONFIGURATION' => config }, 'bash', '-eo', 'pipefail',
                                    '-c', consumer.fetch('run'), chdir: dir)
        assert_equal "--route both --platform #{platform} --configuration #{config}", out.strip
        assert_equal 42, status.exitstatus
      end
    end
  end

  def test_patch_consumers_stay_on_the_trusted_runner_in_both_package_jobs
    steps = WORKFLOW.dig('jobs', 'package', 'steps')
    patch = steps.find { |step| step['run'].to_s.include?('scripts/consumer/check-patch.rb') }
    assert_equal "startsWith(github.base_ref || github.ref_name, 'maintenance/')", patch.fetch('if')
    assert_equal '${{ matrix.configuration }}', patch.dig('env', 'CONFIGURATION')
    assert_includes patch.fetch('run'), 'ruby "$trusted/scripts/consumer/check-patch.rb"'
    assert_includes patch.fetch('run'), '--lines "$trusted/.github/repository/release-lines.json" --configuration "$CONFIGURATION"'
    refute patch['continue-on-error']
  end

  def test_full_ci_checks_module_boundaries_and_compiler_access
    commands = WORKFLOW.dig('jobs', 'maintenance', 'steps').reject { |step| step.key?('if') }
                       .flat_map { |step| step.fetch('run', '').lines.map(&:strip) }
    %w[boundaries.rb boundaries_test.rb access.rb].each do |script|
      assert_includes commands, "ruby scripts/modules/#{script}"
    end
  end

  def test_dispatch_requires_the_exact_checked_out_candidate
    plan('workflow_dispatch') do |env, command|
      directory = env.fetch('RUNNER_TEMP')
      File.write(File.join(directory, 'README.md'), 'Documentation-only candidate')
      git(directory, 'add', 'README.md')
      git(directory, 'commit', '-qm', 'Documentation only')
      head = git(directory, 'rev-parse', 'HEAD')
      env.merge!('GITHUB_SHA' => head, 'HEAD_SHA' => head)
      output, status = Open3.capture2e(env.merge('CANDIDATE' => '0' * 40), *command)
      refute status.success?, output
      output, status = Open3.capture2e(env.merge('CANDIDATE' => env.fetch('GITHUB_SHA')), *command)
      assert status.success?, output
      assert_includes File.read(env.fetch('GITHUB_OUTPUT')), "sha=#{head}\n"
      assert_includes File.read(env.fetch('GITHUB_OUTPUT')), "rule=release-candidate\n"
      # The trusted gate and older maintenance workflows consume this plan.
      assert_includes File.read(env.fetch('GITHUB_OUTPUT')), 'checks=["full","docc","guide-examples"]'
    end
  end

  def test_maintainer_and_pilcrow_use_local_qa_for_framework_and_patch_changes
    assert_equal 'local', pr_plan('UndoKit/History.swift')['mode']
    assert_equal 'local', pr_plan('UndoKitDraftJournals/Value.swift', 'UndoKitDraftJournalsTests/ValueTests.swift')['mode']
    assert_equal 'local', pr_plan('UndoKitHistoryIntegrity/Value.swift', 'UndoKitHistoryIntegrityTests/ValueTests.swift')['mode']
    result = pr_plan('UndoKitPersistence/Store.swift', '.github/maintenance/1.0/127.json', author: 368341868)
    assert_equal '[]', result['checks']
    assert_equal 'local-qa', result['rule']
  end

  def test_external_or_uncertain_origins_require_full_checks_even_for_prose
    [{repository: 5}, {author: 5}, {sender: 5}, {repository: nil}, {author: nil}].each do |origin|
      assert_equal 'full', pr_plan('README.md', **origin)['mode'], origin.inspect
    end
  end

  def test_routine_mixed_pr_keeps_prose_on_linux_and_examples_local
    result = pr_plan('UndoKit/History.swift', 'UndoKit/UndoKit.docc/Guide.md')
    assert_equal '["prose"]', result['checks']
    assert_equal 'local-documentation', result['rule']
  end

  def test_release_and_unknown_inputs_override_local_qa
    %w[.github/workflows/documentation.yml .github/repository/settings.json scripts/release/prepare.rb
       Project.xcconfig Package.swift docs/maintenance/qualification.md docs/signing-identity.md
       Examples/DurableNotes/Package@swift-6.4.swift UndoKit/UndoKit.docc/Code.swift unrecognized.dat].each do |path|
      assert_equal 'full', pr_plan('UndoKit/History.swift', path)['mode'], path
    end
  end

  def test_pr_cannot_classify_itself_as_prose
    plan('pull_request') do |env, command|
      dir = env.fetch('RUNNER_TEMP')
      File.write(File.join(dir, 'scripts/maintenance/ci-changes.rb'), 'abort "executed the proposed classifier"')
      git(dir, 'commit', '-qam', 'replace classifier')
      head = git(dir, 'rev-parse', 'HEAD')
      output, status = Open3.capture2e(env.merge('BASE' => env['GITHUB_SHA'], 'GITHUB_SHA' => head,
                                                'HEAD_SHA' => head), *command)
      assert status.success?, output
      assert_includes File.read(env.fetch('GITHUB_OUTPUT')), "mode=full\n"
    end
  end

  def test_classification_failure_still_reports_all_dependencies
    plan('pull_request') do |env, _|
      dir = env.fetch('RUNNER_TEMP')
      FileUtils.cp(File.join(__dir__, 'ci-gate.rb'), File.join(dir, 'scripts/maintenance/ci-gate.rb'))
      git(dir, 'add', '.')
      git(dir, 'commit', '-qm', 'trusted gate')
      git(dir, 'update-ref', 'refs/remotes/origin/main', 'HEAD')
      File.write(File.join(dir, 'scripts/maintenance/ci-gate.rb'), 'exit 0')
      gate = WORKFLOW.fetch('jobs').fetch('gate')
      command = gate.fetch('steps').find { |step| step.dig('env', 'NEEDS_JSON') }.fetch('run')
      env.merge!('EXPECTED_SHA' => git(dir, 'rev-parse', 'HEAD'), 'POLICY' => '',
                 'NEEDS_JSON' => '{"classify":{"result":"failure","outputs":{}}}',
                 'GITHUB_STEP_SUMMARY' => File.join(dir, 'summary'))
      output, status = Open3.capture2e(env, 'bash', '-eo', 'pipefail', '-c', command, chdir: dir)
      refute status.success?, output
      gate.fetch('needs').each { |name| assert_includes output, "- #{name} " }
    end
  end

  def test_completed_job_minutes_exclude_waiting_and_count_parallel_jobs
    script = WORKFLOW.fetch('jobs').fetch('gate').fetch('steps').last.fetch('run')
    Dir.mktmpdir do |dir|
      summary = File.join(dir, 'summary')
      input = '{"jobs":[{"name":"first","started_at":"2026-01-01T00:00:00Z","completed_at":"2026-01-01T00:01:00Z"},
                        {"name":"second","started_at":"2026-01-01T00:00:00Z","completed_at":"2026-01-01T00:02:00Z"}]}'
      out, status = Open3.capture2e({ 'GITHUB_STEP_SUMMARY' => summary }, 'bash', '-eo', 'pipefail',
                                   '-c', "gh() { cat; }\n" + script, stdin_data: input)
      assert status.success?, out
      assert_includes File.read(summary), '120s'
      assert_includes File.read(summary), 'excluding gate): 3'
    end
  end

  def pr_plan(*paths, author: 2736774, sender: 2736774, repository: 1410872205)
    plan('pull_request') do |env, command|
      dir = env.fetch('RUNNER_TEMP')
      paths.each do |path|
        FileUtils.mkdir_p(File.join(dir, File.dirname(path)))
        File.write(File.join(dir, path), '# change')
      end
      git(dir, 'add', '--', *paths)
      git(dir, 'commit', '-qm', 'change')
      head = git(dir, 'rev-parse', 'HEAD')
      event = {sender: {id: sender}, pull_request: {user: {id: author}, head: {repo: {id: repository}, sha: head},
               base: {repo: {id: 1410872205}, sha: env['GITHUB_SHA']}}}
      File.write(env.fetch('GITHUB_EVENT_PATH'), JSON.generate(event))
      output, status = Open3.capture2e(env.merge('BASE' => env['GITHUB_SHA'], 'GITHUB_SHA' => head,
                                                'HEAD_SHA' => head), *command)
      assert status.success?, output
      result = File.read(env.fetch('GITHUB_OUTPUT')).lines.map { |line| line.strip.split('=', 2) }.to_h
      assert_equal head, result['sha']
      result
    end
  end

  def plan(event)
    Dir.mktmpdir do |dir|
      git(dir, 'init', '-q')
      path = 'scripts/maintenance/ci-changes.rb'
      FileUtils.mkdir_p(File.join(dir, File.dirname(path)))
      FileUtils.cp(File.join(__dir__, 'ci-changes.rb'), File.join(dir, path))
      git(dir, 'add', '.')
      git(dir, 'commit', '-qm', 'base')
      sha = git(dir, 'rev-parse', 'HEAD')
      git(dir, 'update-ref', 'refs/remotes/origin/main', sha)
      env = { 'GITHUB_EVENT_NAME' => event, 'GITHUB_REF' => 'refs/heads/main',
              'GITHUB_SHA' => sha, 'HEAD_SHA' => sha, 'BASE' => '', 'RUNNER_TEMP' => dir,
              'GITHUB_EVENT_PATH' => File.join(dir, 'event.json'), 'GITHUB_OUTPUT' => File.join(dir, 'output') }
      File.write(env.fetch('GITHUB_EVENT_PATH'), '{}')
      script = WORKFLOW.fetch('jobs').fetch('classify').fetch('steps').find { |step| step['id'] == 'plan' }.fetch('run')
      yield env, ['bash', '-eo', 'pipefail', '-c', script, { chdir: dir }]
    end
  end

  def git(dir, *args)
    out, status = Open3.capture2e('git', '-C', dir, '-c', 'commit.gpgsign=false',
                                 '-c', 'user.name=Fixture', '-c', 'user.email=ci@example.invalid', *args)
    raise out unless status.success?

    out.strip
  end
end
