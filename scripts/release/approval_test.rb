# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'minitest/autorun'
require 'tmpdir'
require 'time'
require_relative 'preparation-fixture'
require_relative 'qualification-fixture'

class ReleaseApprovalTest < Minitest::Test
  include PreparationFixture
  include QualificationFixture

  def setup
    @root = Dir.mktmpdir('undokit-approval-')
    @state = File.join(@root, 'preparation')
    @package = File.join(@root, 'package')
    @notes = File.join(@root, 'notes.md')
    File.write(@notes, "Fix history recovery.\n")
    @options, @env = preparation_fixture(@root)
    @env['GITHUB_ACTIONS'] = nil
    @tools = File.dirname(@options.fetch(:command))
    @snapshot = @env.fetch('UNDOKIT_PREFLIGHT_FIXTURE')
  end

  def prepare_release
    output, status = prepare_command('prepare', @options, @state, @env)
    assert status.success?, output
    @prepared = JSON.parse(output)
    qualify_and_freeze
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_review_presents_the_exact_plan_without_deciding
    prepare_release
    review = success('review')
    plan = review.fetch('release')
    assert_equal ['0.2.0', '9', @options[:commit], @prepared['candidateID']],
                 plan.values_at('releaseVersion', 'frameworkBuildNumber', 'sourceCommit', 'candidateID')
    assert_equal JSON.parse(File.read(@inventory)).fetch('assets'), plan.fetch('assets')
    assert_equal ['0.2.0', true, 'Folio-Suite/UndoKit'], plan.values_at('tag', 'latest', 'repository')
    assert_equal [], plan.fetch('fixes')
    assert_equal [], plan.fetch('openObligations')
    assert_equal 'passed', plan.fetch('qualifications').fetch('installed-binary')
    assert_includes plan.fetch('limits').first.fetch('limitation'), 'Intel'
    assert_equal File.read(@notes), review.fetch('notes')
    assert_match(/\A[0-9a-f]{64}\z/, review.fetch('reviewSHA256'))
    assert_empty Dir.glob(File.join(@state, 'decisions', '*.json'))
  end

  def test_latest_advances_relative_to_the_stable_release_even_with_a_newer_preview
    git(@options, 'checkout', '-qb', 'preview')
    File.write(File.join(@options[:source], 'Project.xcconfig'), "MARKETING_VERSION = 0.3.0\nCURRENT_PROJECT_VERSION = 8\n")
    git_commit(@options, 'Preview release')
    preview = git(@options, 'rev-parse', 'HEAD')
    git(@options, '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'tag', '-am', 'Preview', '0.3.0')
    git(@options, 'checkout', '-q', 'main')
    data = JSON.parse(File.read(@snapshot))
    data['releases'] << {'tagName' => '0.3.0', 'isPrerelease' => true, 'isLatest' => false, 'isDraft' => false}
    data['inventory']['published'] << {'version' => '0.3.0', 'frameworkBuildNumber' => '8',
                                       'sourceCommit' => preview, 'archiveSHA256' => 'c' * 64}
    File.write(@snapshot, JSON.generate(data))
    @options[:reviewed_inventory] = Digest::SHA256.hexdigest(JSON.generate(data['inventory'].reject { |k, _| k == 'observedAtUTC' }))
    prepare_release
    assert_equal true, success('review').dig('release', 'latest')
  end

  def test_unpublished_recovery_fix_needs_both_recovery_checks_and_lists_the_future_obligation
    branch = 'maintenance/0.2'
    start = @options.fetch(:commit)
    git(@options, 'checkout', '-qb', branch)
    record = File.join(@options[:source], '.github/maintenance/0.2/127.json')
    FileUtils.mkdir_p(File.dirname(record))
    File.write(record, JSON.generate(line: '0.2', issue: 127,
               forward_ports: [{required_by: '0.3.0', issue: 130, regression: 'Preserve History.'}]))
    git_commit(@options, 'Fix history recovery')
    @options.merge!(branch: branch, commit: git(@options, 'rev-parse', 'HEAD'))
    git(@options, 'update-ref', "refs/remotes/origin/#{branch}", @options[:commit])
    git(@options, 'checkout', '-q', 'main')
    registry = File.join(@options[:source], '.github/repository/release-lines.json')
    lines = JSON.parse(File.read(registry))
    lines['lines'][1].merge!('branch' => branch, 'state' => 'qualifying', 'startCommit' => start)
    lines['lines'] << {'line' => '0.3', 'branch' => 'main', 'state' => 'development', 'targetVersion' => '0.3.0'}
    File.write(registry, JSON.generate(lines))
    git_commit(@options, 'Cut qualification branch')
    main = git(@options, 'rev-parse', 'HEAD')
    git(@options, 'update-ref', 'refs/remotes/origin/main', main)
    git(@options, 'checkout', '-q', branch)
    data = JSON.parse(File.read(@snapshot))
    data['branchTips'].merge!('main' => main, branch => @options[:commit])
    data['ci'].merge!('headBranch' => branch, 'headSha' => @options[:commit])
    File.write(@snapshot, JSON.generate(data))
    artifacts(@options)
    prepare_release
    plan = success('review').fetch('release')
    assert_equal 127, plan.fetch('fixes').first.fetch('issue')
    assert_equal '0.3.0', plan.fetch('openObligations').first.fetch('requiredBy')
    assert_equal 'recovery-patch', plan.fetch('profile')
    change_report do |report|
      report['profile'] = 'standard'
      report['checks'].reject! { |check| check['check'].start_with?('recovery-') }
    end
    blocked('review')
  end

  def test_even_a_new_inventory_digest_cannot_hide_missing_limits_or_a_different_audit
    prepare_release
    [lambda { |report| report.delete('currentRuntimes') },
     lambda { |report| report.fetch('checks').first.delete('environment') },
     lambda { |report| report.fetch('checks').first['toolchain']['xcodeVersion'] = '25.0' },
     lambda { |report| report.fetch('checks').find { |check| check['check'] == 'iphone-current' }['environment']['platform'] = 'macOS' },
     lambda { |report| report.fetch('checks').find { |check| check['check'] == 'physical-behavior' }.merge!(
       'status' => 'waived', 'required' => false, 'authority' => 'invalid', 'limitation' => 'unknown') },
     lambda { |report| report.fetch('forwardPorts')['destinations'] = [{'status' => 'pending'}] },
     lambda { |report| report.fetch('checks').find { |check| check['check'] == 'intel-runtime' }.delete('limitation') }].each do |change|
      change_report(&change)
      blocked('review')
    end
  end

  def test_explicit_decisions_share_the_plan_but_preserve_channel_and_do_not_duplicate
    prepare_release
    review = success('review')
    first = success('decide', *decision(review, 'cli'))
    assert_equal first, success('decide', *decision(review, 'cli'))
    second = success('decide', *decision(success('review'), 'codex'))
    assert_equal ['cli', 'codex'], [first, second].map { |result| result.dig('record', 'channel') }
    [first, second].each do |result|
      record = result.fetch('record')
      assert_equal review.fetch('release'), record.fetch('release')
      assert_equal ['approve', 'ctwelve', EVIDENCE], record.values_at('decision', 'approver', 'evidence')
      assert Time.iso8601(record.fetch('decidedAtUTC')).utc?
      refute_includes JSON.generate(record), @root
      refute_includes JSON.generate(record), 'Synthetic Fixture'
      refute_includes JSON.generate(record), File.read(@notes).strip
    end
    files = Dir.glob(File.join(@state, 'decisions', '*.json')).sort
    assert_equal 2, files.size
    assert_equal 0o600, File.stat(files.last).mode & 0o777
    assert_equal second.fetch('recordSHA256'), Digest::SHA256.file(files.last).hexdigest
    success('decide', *decision(success('review'), 'codex', 'refuse'))
    File.rename(files.first, File.join(@root, 'lost.json'))
    blocked('verify', '--record-sha256', second.fetch('recordSHA256'))
    File.write(files.first, JSON.generate(first.fetch('record').merge('decision' => 'refuse')))
    blocked('review')
  end

  def test_verification_requires_the_current_explicit_approval_and_refusal_revokes_it
    prepare_release
    review = success('review')
    blocked('verify', '--record-sha256', '0' * 64)
    blocked('decide', *decision(review, 'cli', ''))
    blocked('decide', *decision(review, 'codex')[0...-2])
    blocked('decide', *decision(review, 'cli')[0...-1], 'private chat transcript')
    assert_empty Dir.glob(File.join(@state, 'decisions', '*.json'))
    approval = success('decide', *decision(review, 'codex'))
    flags = ['--record-sha256', approval.fetch('recordSHA256')]
    assert_equal 'approved', success('verify', *flags).fetch('status')
    blocked('verify', '--record-sha256', 'f' * 64)
    refusal = success('decide', *decision(success('review'), 'cli', 'refuse'))
    blocked('verify', *flags)
    blocked('verify', '--record-sha256', refusal.fetch('recordSHA256'))
    blocked('decide', *decision(review, 'codex'))
  end

  def test_rechecks_target_files_ci_inventory_and_history_before_publication
    prepare_release
    request = success('review')
    approval = success('decide', *decision(request, 'cli'))
    flags = ['--record-sha256', approval.fetch('recordSHA256')]
    blocked('verify', *flags, issue: '93')
    blocked('verify', *flags, latest: 'no')
    notes = File.read(@notes)
    File.write(@notes, 'different notes')
    blocked('verify', *flags)
    File.write(@notes, notes)
    zip = Dir[File.join(@package, 'assets', '*.zip')].fetch(0)
    original = File.binread(zip)
    File.binwrite(zip, 'other bytes')
    blocked('verify', *flags)
    File.binwrite(zip, original)

    snapshot = File.read(@snapshot)
    [lambda { |data| data['ci']['full'] = false },
     lambda { |data| data['inventory']['published'].first['frameworkBuildNumber'] = '9' },
     lambda { |data| data['branchTips']['main'] = 'b' * 40 }].each do |change|
      data = JSON.parse(snapshot)
      change.call(data)
      File.write(@snapshot, JSON.generate(data))
      blocked('verify', *flags)
    end
    data = JSON.parse(snapshot)
    data['inventory']['observedAtUTC'] = '2026-12-13T00:00:00Z'
    File.write(@snapshot, JSON.generate(data))
    assert_equal 'approved', success('verify', *flags).fetch('status')

    # A concurrent patch creates a regression obligation for this very candidate.
    branch = 'maintenance/0.1'
    git(@options, 'checkout', '-qb', branch, data.fetch('branchTips').fetch(branch))
    record = File.join(@options[:source], '.github/maintenance/0.1/127.json')
    FileUtils.mkdir_p(File.dirname(record))
    File.write(record, JSON.generate(line: '0.1', issue: 127,
              forward_ports: [{required_by: '0.2.0', issue: 130, regression: 'Preserve History.'}]))
    git_commit(@options, 'Add production fix')
    data['branchTips'][branch] = git(@options, 'rev-parse', 'HEAD')
    git(@options, 'update-ref', "refs/remotes/origin/#{branch}", data['branchTips'][branch])
    git(@options, 'checkout', '-q', 'main')
    File.write(@snapshot, JSON.generate(data))
    blocked('verify', *flags)
  end

  def test_sanitized_entry_requires_separate_consent_and_recovers_a_lost_response
    prepare_release
    comments = File.join(@root, 'comments.json')
    File.write(comments, '[]')
    @env['COMMENTS'] = comments
    gh = File.join(@env.fetch('PATH').split(File::PATH_SEPARATOR).first, 'gh')
    File.write(gh, <<~'RUBY')
      #!/usr/bin/env ruby
      require 'json'
      path = ENV.fetch('COMMENTS')
      comments = JSON.parse(File.read(path))
      user = {login: 'ctwelve', id: 2736774}
      case ARGV.last
      when 'user'
        puts JSON.generate(user)
      when 'repos/Folio-Suite/UndoKit/issues/92/comments?per_page=100'
        puts JSON.generate([[], comments])
      when 'repos/Folio-Suite/UndoKit/issues/92/comments'
        abort unless ARGV.include?('POST')
        comments << {id: 100, user: user, body: JSON.parse(STDIN.read).fetch('body')}
        File.write(path, JSON.generate(comments))
        abort 'private chat transcript'
      else
        abort
      end
    RUBY
    File.chmod(0o755, gh)
    approval = success('decide', *decision(success('review'), 'codex'))
    flags = ['--record-sha256', approval.fetch('recordSHA256')]
    entry = success('entry', *flags)
    text = entry.fetch('body')
    assert_includes text, @prepared.fetch('candidateID')
    approval.dig('record', 'release', 'assets').each { |name, sha| assert_includes text, name; assert_includes text, sha }
    [@root, 'Fix history recovery', EVIDENCE, 'Synthetic Fixture', 'codex'].each { |value| refute_includes text, value }
    blocked('post', *flags)
    blocked('post', *flags, '--confirm-entry-sha256', 'a' * 64)
    assert_empty JSON.parse(File.read(comments))
    flags += ['--confirm-entry-sha256', entry.fetch('entrySHA256')]
    blocked('post', *flags)
    assert_equal 100, success('post', *flags).fetch('commentID')
    assert_equal [text], JSON.parse(File.read(comments)).map { |comment| comment.fetch('body') }
    File.write(comments, '[]')
    blocked('post', *flags)
    assert_empty JSON.parse(File.read(comments))
  end

  private

  def blocked(command, *args, **options)
    output, status = invoke(command, *args, **options)
    refute status.success?, output
    refute_includes output, 'private chat transcript'
  end

  EVIDENCE = 'urn:uuid:12345678-1234-4321-9876-123456789abc'

  def decision(review, channel, choice = 'approve')
    ['--review-sha256', review.fetch('reviewSHA256'), '--decision', choice,
     '--approver', 'ctwelve', '--channel', channel, '--evidence', EVIDENCE]
  end

  def change_report
    inventory = JSON.parse(File.read(@inventory))
    name = inventory.fetch('assets').keys.find { |key| key.end_with?('-qualification.json') }
    path = File.join(@package, 'assets', name)
    @original ||= File.read(path)
    report = JSON.parse(@original)
    yield report
    File.write(path, JSON.generate(report))
    inventory['assets'][name] = Digest::SHA256.file(path).hexdigest
    File.write(@inventory, JSON.generate(inventory))
    @digest = Digest::SHA256.file(@inventory).hexdigest
  end

  def qualify_and_freeze
    output = File.join(@root, 'qualification')
    options = @options.merge(branch: @options.fetch(:branch, 'main'), candidate: @prepared.fetch('candidate'), output: output,
                             manifest_sha256: @prepared.fetch('manifestSHA256'), environment: @env)
    releases = File.join(@root, 'releases.json')
    File.write(releases, JSON.generate(JSON.parse(File.read(@snapshot)).fetch('releases')))
    _, error, status = qualify_command(options, '--releases', releases, '--reviews', File.join(@root, 'reviews.json'),
                                      '--current-macos', '27.2', '--current-ios', '27.2', '--current-ipados', '27.2')
    assert_equal 1, status.exitstatus, error
    # Only the outcomes are synthetic. Retain the actual CLI identities and archive bytes.
    report = qualification_report(options)
    report['readyForApproval'] = true
    assert_equal 'pass', report.dig('forwardPorts', 'status')
    report['checks'].each do |check|
      next unless check['required']

      name = check.fetch('check')
      platform = case name
                 when /\Aipad/ then 'iPadOS'
                 when /\Aiphone/, 'native-ios-debug', 'mobile-interruption', 'scale-ios' then 'iOS'
                 else 'macOS'
                 end
      version = name.end_with?('-floor') ? (platform == 'macOS' ? '14.7' : '17.5') : '27.2'
      check.merge!('status' => 'passed', 'toolchain' => report.dig('candidate', 'toolchain'),
                   'environment' => {'platform' => platform, 'osVersion' => version, 'osBuild' => '27B52',
                                     'execution' => 'hardware', 'architecture' => 'arm64'})
    end
    qualification = File.join(output, 'qualification.json')
    File.write(qualification, JSON.pretty_generate(report))
    text, result = Open3.capture2e(@env, RbConfig.ruby, File.join(@tools, 'assets.rb'), 'freeze',
                                  '--candidate', options[:candidate], '--manifest-sha256', options[:manifest_sha256],
                                  '--qualification', qualification, '--qualification-sha256', Digest::SHA256.file(qualification).hexdigest,
                                  '--output', @package)
    assert result.success?, text
    @inventory = File.join(@package, 'inventory.json')
    @digest = Digest::SHA256.file(@inventory).hexdigest
  end

  def invoke(command, *extra, latest: 'yes', issue: '92')
    Open3.capture2e(@env, RbConfig.ruby, File.join(@tools, 'approval.rb'), command,
                    '--state', @state, '--package', @package, '--inventory-sha256', @digest,
                    '--notes', @notes, '--latest', latest, '--issue', issue, *extra)
  end

  def success(command, *args)
    output, status = invoke(command, *args)
    assert status.success?, output
    JSON.parse(output)
  end
end
