# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'minitest/autorun'
require_relative 'approval-fixture'

class PublicationTest < Minitest::Test
  include ApprovalFixture

  def setup
    super
    @env.merge!('HOME' => @root, 'GIT_ALLOW_PROTOCOL' => 'file', 'GIT_CONFIG_NOSYSTEM' => '1')
    @remote = File.join(@root, 'remote.json')
    @env['REMOTE'] = @remote
    File.write(@remote, JSON.generate('enabled' => false))
    gh = File.join(@root, 'bin', 'gh')
    FileUtils.cp(File.join(__dir__, 'publication-fixture.rb'), gh)
    File.chmod(0o755, gh)
  end

  def test_requires_immutable_releases_before_writing
    approve
    output, status = publish
    refute status.success?, output
    assert_includes output, 'immutable releases'
    assert_equal({'enabled' => false}, remote)
  end

  def test_rechecks_approved_dispatch_build_source_and_decision
    approve
    File.write(@remote, JSON.generate('enabled' => true))
    original = File.read(@snapshot)
    [lambda { |s| s['ci']['runAttempt'] += 1 },
     lambda { |s| s['ci']['full'] = false },
     lambda { |s| s['inventory']['published'].first['frameworkBuildNumber'] = '9' },
     lambda { |s| s['branchTips']['main'] = 'f' * 40 }].each do |change|
      data = JSON.parse(original)
      change.call(data)
      File.write(@snapshot, JSON.generate(data))
      refused
    end
    File.write(@snapshot, original)
    success('decide', *decision(success('review'), 'cli', 'refuse'))
    refused
    assert_equal({'enabled' => true}, remote)
  end

  def test_restarts_each_interrupted_upload_without_replacing_successful_assets
    approve
    enable
    @plan.fetch('assets').keys.sort.each_with_index do |name, index|
      update('failUpload' => name)
      assert_includes refused, name
      draft = remote.fetch('release')
      assert_equal [true, @plan['tag'], @options[:commit], File.read(@notes)],
                   draft.values_at('draft', 'tag_name', 'target_commitish', 'body')
      assert_equal @plan['assets'].keys.sort.take(index), draft.fetch('assets').map { |a| a['name'] }
    end
    update('failUpload' => nil, 'loseUpload' => @plan['assets'].keys.sort.last)
    refused
    assert_equal 5, remote.fetch('release').fetch('assets').size
    assert_equal 1, remote.fetch('draftsCreated')
    assert_equal @plan['assets'].keys.sort, remote.fetch('uploads')
  end

  def test_promotes_verified_signed_tag_and_exact_downloads_as_latest
    approve
    enable
    output, status = publish
    assert status.success?, output
    receipt = JSON.parse(output)
    assert_equal 'verified publication', receipt['lastCompletedStep']
    assert_equal 'https://github.com/Folio-Suite/UndoKit/releases/tag/0.2.0', receipt['releaseURL']
    assert_equal @plan['assets'], receipt['assets']
    assert_equal [false, true], remote.fetch('release').values_at('draft', 'immutable')
    assert_equal '0.2.0', remote['latest']
    assert_equal 'true', remote['make_latest']
    assert_equal receipt['tagObject'], tag_git('rev-parse', 'refs/tags/0.2.0')
    assert_equal @options[:commit], tag_git('rev-parse', 'refs/tags/0.2.0^{commit}')
    tag_git('verify-tag', 'refs/tags/0.2.0')
    assert_equal receipt, JSON.parse(File.read(File.join(@state, 'publication.json')))
  end

  def test_lost_publication_response_verifies_public_bytes_without_promoting_again
    approve
    enable
    update('losePublication' => true)
    assert_includes refused, 'public tag'
    assert_equal false, remote['release']['draft']
    before = remote
    File.write(@snapshot, '{}') # A published version cannot pass unpublished-version preflight.
    output, status = publish
    assert status.success?, output
    assert_equal 'verified publication', JSON.parse(output)['lastCompletedStep']
    assert_equal before, remote
    assert_equal 1, remote['promotions']
    update('bytes' => before['bytes'].merge('2' => 'YmFk'))
    assert_includes refused, 'downloaded bytes differ'
    update('bytes' => before['bytes'], 'release' => before['release'].merge('immutable' => false))
    assert_includes refused, 'mutable'
    update('release' => before['release'], 'latest' => '0.1.0')
    assert_includes refused, 'Latest'
    assert_equal 1, remote['promotions']
  end

  def test_failed_publication_detects_moved_tag_and_rechecks_ci_before_resuming_same_draft
    approve
    enable
    update('failPublish' => true)
    assert_includes refused, 'public tag'
    signed = tag_git('rev-parse', 'refs/tags/0.2.0')
    system(@env, 'git', '-C', @options[:source], 'fetch', '-q', @env.fetch('TAG_FIXTURE'),
           'refs/tags/0.2.0:refs/tags/0.2.0', exception: true)
    assert_equal true, remote.fetch('release')['draft']
    update('failPublish' => false, 'tagOverride' => 'b' * 40)
    assert_includes refused, 'tag'
    update('tagOverride' => nil)
    original = File.read(@snapshot)
    data = JSON.parse(original)
    data['ci']['runAttempt'] += 1
    File.write(@snapshot, JSON.generate(data))
    refused
    assert remote.fetch('release')['draft']
    File.write(@snapshot, original)
    output, status = publish
    assert status.success?, output
    assert_equal signed, JSON.parse(output)['tagObject']
    assert_equal 5, remote['uploads'].size
    assert_equal 1, remote['promotions']
  end

  def test_lost_creation_response_recovers_only_matching_draft_and_rejects_asset_conflicts
    approve
    enable
    update('loseDraft' => true)
    refused
    draft = remote.fetch('release')
    update('release' => draft.merge('body' => 'Unexpected notes'))
    assert_includes refused, 'draft'
    update('release' => draft, 'failUpload' => @plan['assets'].keys.sort[1])
    assert_includes refused, @plan['assets'].keys.sort[1]
    partial = remote.fetch('release')
    assert_equal 1, partial['assets'].size
    partial['assets'].first['digest'] = 'sha256:' + '0' * 64
    update('release' => partial, 'failUpload' => nil)
    assert_includes refused, 'asset'
    assert_equal partial, remote.fetch('release')
    assert_equal 1, remote['draftsCreated']
  end

  def test_older_exception_leaves_1_1_0_as_latest
    older_patch
    approve('no')
    enable
    output, status = publish
    assert status.success?, output
    assert_equal '1.0.1', JSON.parse(output)['tag']
    assert_equal 'false', remote['make_latest']
    assert_equal '1.1.0', remote['latest']
  end

  def test_another_promotion_uses_the_same_machine_lock_even_with_a_different_state
    @receipt = @digest = 'a' * 64
    @latest = 'yes'
    pause = File.join(@root, 'pause')
    first = Thread.new { publish(@env.merge('PAUSE_PUBLISHER' => pause), File.join(@root, 'another-state')) }
    begin
      100.times do
        break if File.exist?(pause)
        sleep 0.05
      end
      assert File.exist?(pause)
      assert_includes refused, 'another publication'
    ensure
      FileUtils.rm_f(pause)
      first.value
    end
  end

  def test_stale_ci_during_upload_stops_before_making_any_tag_public
    approve
    enable
    update('changeAttempt' => true)
    refused
    assert remote['release']['draft']
    assert_empty tag_git('tag', '--list')
  end

  def test_asset_replaced_during_final_download_cannot_be_published
    approve
    enable
    update('replaceDuringDownload' => true)
    refused
    assert remote['release']['draft'], 'the changed draft must stay private'
    assert_equal 91, remote['release']['assets'].first['id']
    assert_nil remote['promotions']
  end

  def test_retained_signed_tag_survives_an_interrupted_signature_check
    approve
    enable
    signers = File.join(@root, 'signers')
    File.rename(signers, signers + '.offline')
    refused
    assert_empty tag_git('tag', '--list')
    retained = tag_git('--git-dir', File.join(@state, 'publication.git'), 'rev-parse', 'refs/tags/0.2.0')
    File.rename(signers + '.offline', signers)
    output, status = publish
    assert status.success?, output
    assert_equal retained, JSON.parse(output)['tagObject']
    assert_equal retained, tag_git('rev-parse', 'refs/tags/0.2.0')
  end

  def test_tag_push_lost_response_records_what_is_public_before_retry
    approve
    enable
    shim = File.join(@root, 'bin', 'git')
    File.write(shim, <<~'SH')
      #!/bin/sh
      case " $* " in
        *" push "*) /usr/bin/git "$@" && exit 1 ;;
        *) exec /usr/bin/git "$@" ;;
      esac
    SH
    File.chmod(0o755, shim)
    assert_includes refused, 'tag 0.2.0 is public'
    progress = JSON.parse(File.read(File.join(@state, 'publication.json')))
    assert_equal 'public', progress['tagStatus']
    assert_equal tag_git('rev-parse', 'refs/tags/0.2.0'), progress['tagObject']
    assert remote['release']['draft']
    output, status = publish
    assert status.success?, output
    assert_equal progress['tagObject'], JSON.parse(output)['tagObject']
  end

  private

  def older_patch
    config = File.join(@options[:source], 'Project.xcconfig')
    snapshot = JSON.parse(File.read(@snapshot))
    snapshot['branchTips'] = {}
    snapshot['releases'] = []
    snapshot['inventory']['published'] = []
    lines = %w[1.0 1.1].each_with_index.map do |line, index|
      branch = "maintenance/#{line}"
      version = "#{line}.0"
      build = (index + 7).to_s
      File.write(config, "MARKETING_VERSION = #{version}\nCURRENT_PROJECT_VERSION = #{build}\n")
      git_commit(@options, "Publish #{line}")
      git(@options, '-c', 'user.name=Fixture', '-c', 'user.email=test@example.invalid', 'tag', '-am', 'Fixture', version)
      sha = git(@options, 'rev-parse', 'HEAD')
      snapshot['branchTips'][branch] = sha
      snapshot['releases'] << {tagName: version, isDraft: false, isLatest: index == 1, isPrerelease: false}
      snapshot['inventory']['published'] << {version: version, sourceCommit: sha, frameworkBuildNumber: build, archiveSHA256: 'a' * 64}
      {branch: branch, line: line, state: index.zero? ? 'inactive' : 'supported', startCommit: sha,
       publishedVersion: version, publishedBuild: build, targetVersion: "#{line}.1"}
    end
    lines.first[:exceptionalBackportApproval] = 'Fixture backport'
    lines << {branch: 'main', line: '1.2', state: 'development', targetVersion: '1.2.0'}
    File.write(File.join(@options[:source], '.github/repository/release-lines.json'), JSON.generate(schemaVersion: 1, lines: lines))
    git_commit(@options, 'Approve older exception')
    snapshot['branchTips']['main'] = git(@options, 'rev-parse', 'HEAD')
    branch = 'maintenance/1.0'
    git(@options, 'checkout', '-qb', branch, '1.0.0')
    File.write(config, "MARKETING_VERSION = 1.0.1\nCURRENT_PROJECT_VERSION = 9\n")
    git_commit(@options, 'Patch 1.0')
    @options.merge!(version: '1.0.1', branch: branch, commit: git(@options, 'rev-parse', 'HEAD'))
    snapshot['branchTips'][branch] = @options[:commit]
    snapshot['branchTips'].each { |name, head| git(@options, 'update-ref', "refs/remotes/origin/#{name}", head) }
    snapshot['ci'].merge!('headBranch' => branch, 'headSha' => @options[:commit])
    snapshot['milestone']['title'] = '1.0.1'
    File.write(@snapshot, JSON.generate(snapshot))
    @options[:reviewed_inventory] = Digest::SHA256.hexdigest(JSON.generate(snapshot['inventory'].reject { |k, _| k == 'observedAtUTC' }))
    artifacts(@options)
  end

  def tag_git(*args)
    out, status = Open3.capture2e(@env, 'git', '--git-dir', @env.fetch('TAG_FIXTURE'), *args)
    assert status.success?, out
    out.strip
  end

  def enable
    update('enabled' => true, 'latest' => @plan.fetch('previousLatest'), 'uploads' => [], 'draftsCreated' => 0)
    @env['TAG_FIXTURE'] = File.join(@root, 'tags.git')
    tag_git('init', '--bare', '-q')
    key = File.join(@root, 'test-signing-key')
    system(@env, 'ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', key, exception: true)
    signers = File.join(@root, 'signers')
    File.write(signers, "test@example.invalid #{File.read(key + '.pub')}")
    @env['GIT_CONFIG_GLOBAL'] = File.join(@root, 'gitconfig')
    {'user.name' => 'Synthetic fixture', 'user.email' => 'test@example.invalid',
     'gpg.format' => 'ssh', 'user.signingkey' => key, 'gpg.ssh.allowedSignersFile' => signers,
     "url.#{@env['TAG_FIXTURE']}.pushInsteadOf" => 'https://github.com/Folio-Suite/UndoKit.git'}.each do |name, value|
      tag_git('config', '--global', name, value)
    end
  end

  def update(fields)
    File.write(@remote, JSON.generate(remote.merge(fields)))
  end

  def refused
    output, status = publish
    refute status.success?, output
    refute_includes output, @root
    output
  end

  def remote
    JSON.parse(File.read(@remote))
  end

  def approve(latest = 'yes')
    @latest = latest
    prepare_release
    review, status = invoke('review', latest: latest)
    assert status.success?, review
    output, status = invoke('decide', *decision(JSON.parse(review), 'cli'), latest: latest)
    assert status.success?, output
    record = JSON.parse(output)
    @receipt = record.fetch('recordSHA256')
    @plan = record.dig('record', 'release')
  end

  def publish(env = @env, state = @state)
    Open3.capture2e(env, RbConfig.ruby, File.join(@tools, 'publish.rb'),
                    *approval_inputs(state, @latest, '92'), '--record-sha256', @receipt)
  end
end
