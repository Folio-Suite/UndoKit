# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'fileutils'
require 'json'
require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'tmpdir'

class ReleaseLinesTest < Minitest::Test
  CLI = File.expand_path('release-lines.rb', __dir__)

  def setup
    @directory = Dir.mktmpdir('undokit-release-lines')
    @repo = File.join(@directory, 'repo')
    FileUtils.mkdir_p(@repo)
    git('init', '-q', '-b', 'main')
    git('config', 'user.name', 'Fixture')
    git('config', 'user.email', 'fixture@example.invalid')
    git('config', 'commit.gpgsign', 'false')
    git('config', 'tag.gpgsign', 'false')
    @production_commit = commit('1.0.0', 5)
    git('branch', 'maintenance/1.0')
    @qualification_commit = commit('1.1.0', 6)
    @published = []
    publish('1.0.0', @production_commit, latest: true)
    @initial = metadata(
      line('1.0.1', 'maintenance/1.0', 'supported', @production_commit, '1.0.0'),
      line('1.1.0', 'main', 'development')
    )
  end

  def teardown
    FileUtils.remove_entry(@directory)
  end

  def test_routine_support_moves_only_at_stable_publication
    assert_valid(@initial, supported: '1.0', development: '1.1')

    git('branch', 'maintenance/1.1', @qualification_commit)
    commit('1.2.0', 7)
    qualifying = metadata(
      @initial['lines'][0],
      line('1.1.0', 'maintenance/1.1', 'qualifying', @qualification_commit),
      line('1.2.0', 'main', 'development')
    )
    assert_valid(qualifying, previous: @initial, supported: '1.0', development: '1.2', qualifying: '1.1')
    dropped = metadata(qualifying['lines'][0], qualifying['lines'][2])
    assert_invalid(dropped, previous: qualifying, error: /Keep qualifying version 1.1.0/)

    moved_deadline = metadata(qualifying['lines'][0],
                              qualifying['lines'][1].merge('targetVersion' => '1.1.1'),
                              qualifying['lines'][2])
    assert_invalid(moved_deadline, previous: qualifying, error: /Keep qualifying version 1.1.0/)

    publish('1.1.0', @qualification_commit, prerelease: true)
    assert_valid(qualifying, previous: @initial, supported: '1.0', development: '1.2', qualifying: '1.1')

    stable = metadata(
      @initial['lines'][0].merge('state' => 'inactive').reject { |key, _| key == 'targetVersion' },
      qualifying['lines'][1].merge('state' => 'supported', 'publishedVersion' => '1.1.0', 'publishedBuild' => '6', 'targetVersion' => '1.1.1'),
      qualifying['lines'][2]
    )
    assert_invalid(stable, previous: qualifying, error: /Verify the published stable release/)
    @published.find { |release| release['tagName'] == '1.1.0' }.merge!('isPrerelease' => false, 'isLatest' => true)
    @published.find { |release| release['tagName'] == '1.0.0' }['isLatest'] = false
    assert_valid(stable, previous: qualifying, supported: '1.1', development: '1.2')
  end

  def test_older_patch_requires_approval_and_keeps_the_supported_line
    git('branch', 'maintenance/1.1', @qualification_commit)
    commit('1.2.0', 7)
    @published[0]['isLatest'] = false
    publish('1.1.0', @qualification_commit, latest: true)
    inactive = @initial['lines'][0].merge('state' => 'inactive').reject { |key, _| key == 'targetVersion' }
    supported = line('1.1.1', 'maintenance/1.1', 'supported', @qualification_commit, '1.1.0')
    supported['publishedBuild'] = '6'
    stable = metadata(inactive, supported, line('1.2.0', 'main', 'development'))
    assert_invalid(stable, branch: 'maintenance/1.0', error: /Obtain maintainer approval/)
    unapproved = metadata(inactive.merge('targetVersion' => '1.0.1'), *stable['lines'].drop(1))
    assert_invalid(unapproved, previous: stable, error: /Obtain maintainer approval/)

    authorized = metadata(unapproved['lines'][0].merge('exceptionalBackportApproval' => 'reviewed approval #101'),
                          *stable['lines'].drop(1))
    assert_valid(authorized, previous: stable, branch: 'maintenance/1.0', supported: '1.1', development: '1.2')
    git('checkout', '-q', 'maintenance/1.0')
    patch = commit('1.0.1', 8)
    publish('1.0.1', patch)
    after = metadata(inactive.merge('publishedVersion' => '1.0.1', 'publishedBuild' => '8'),
                     *stable['lines'].drop(1))
    assert_invalid(after, previous: stable, error: /Restore the reviewed approval/)
    assert_valid(after, previous: authorized, supported: '1.1', development: '1.2')
    assert_invalid(after, branch: 'maintenance/1.0', error: /Obtain maintainer approval/)
    @published.last['isLatest'] = true
    assert_invalid(after, previous: authorized, error: /GitHub Latest/)
  end

  def test_bootstrap_uses_the_published_commit_before_the_branch_exists
    initial = metadata(@initial['lines'][0].merge('pendingBranchCreation' => true), @initial['lines'][1])
    git('branch', '-D', 'maintenance/1.0')
    assert_valid(initial, supported: '1.0', development: '1.1')
    assert_invalid(initial, branch: 'maintenance/1.0', error: /Complete the protected branch bootstrap/)
    git('branch', 'maintenance/1.0', @qualification_commit)
    assert_invalid(initial, error: /wrong starting commit/)
    assert_invalid(@initial, previous: initial, error: /wrong starting commit/)
  end

  def test_qualification_refuses_a_branch_at_the_wrong_starting_commit
    git('branch', 'maintenance/1.1', @production_commit)
    qualifying = metadata(
      @initial['lines'][0],
      line('1.1.0', 'maintenance/1.1', 'qualifying', @qualification_commit),
      line('1.2.0', 'main', 'development')
    )
    assert_invalid(qualifying, previous: @initial, error: /Stop and verify the approved cut/)
  end

  def test_ambiguous_supported_line_has_a_recovery_instruction
    ambiguous = metadata(*@initial['lines'],
                         line('0.2.3', 'maintenance/0.2', 'supported', @production_commit, '0.2.2'))
    assert_invalid(ambiguous, error: /Keep exactly one reviewed supported line/)
  end

  def test_github_publication_requires_its_annotated_tag_and_matching_build
    mismatched = metadata(@initial['lines'][0].merge('publishedBuild' => '6'), @initial['lines'][1])
    assert_invalid(mismatched, error: /reconcile its version and build/)
    @published << { 'tagName' => '0.2.2', 'isLatest' => false, 'isPrerelease' => true, 'isDraft' => false }
    assert_invalid(@initial, error: /Fetch and verify annotated tag 0.2.2/)
  end

  private

  def metadata(*lines)
    { 'schemaVersion' => 1, 'lines' => lines }
  end

  def line(target, branch, state, start_commit = nil, published_version = nil)
    result = { 'line' => target.split('.').take(2).join('.'), 'targetVersion' => target,
               'branch' => branch, 'state' => state }
    result['startCommit'] = start_commit if start_commit
    if published_version
      result['publishedVersion'] = published_version
      result['publishedBuild'] = '5'
    end
    result
  end

  def commit(version, build)
    File.write(File.join(@repo, 'Project.xcconfig'), "MARKETING_VERSION = #{version}\nCURRENT_PROJECT_VERSION = #{build}\n")
    git('add', 'Project.xcconfig')
    git('commit', '-qm', version)
    git('rev-parse', 'HEAD').strip
  end

  def publish(version, commit, latest: false, prerelease: false)
    git('tag', '-am', version, version, commit)
    @published << { 'tagName' => version, 'isLatest' => latest, 'isPrerelease' => prerelease, 'isDraft' => false }
  end

  def git(*arguments)
    stdout, stderr, status = Open3.capture3('git', '-C', @repo, *arguments)
    raise stderr unless status.success?

    stdout
  end

  def write_json(name, data)
    File.join(@directory, "#{name}.json").tap do |path|
      File.write(path, JSON.generate(data))
    end
  end

  def validate(current, previous, branch)
    arguments = ['--root', @repo, '--ref-prefix', 'refs/heads',
                 '--metadata', write_json('current', current), '--releases', write_json('releases', @published)]
    arguments.concat(['--previous', write_json('previous', previous)]) if previous
    arguments.concat(['--target-branch', branch]) if branch
    Open3.capture3(RbConfig.ruby, CLI, *arguments)
  end

  def assert_valid(current, previous: nil, branch: nil, supported:, development:, qualifying: nil)
    stdout, stderr, status = validate(current, previous, branch)
    assert status.success?, stderr
    assert_equal({ 'supported' => supported, 'development' => development, 'qualifying' => qualifying },
                 JSON.parse(stdout).slice('supported', 'development', 'qualifying'))
  end

  def assert_invalid(current, previous: nil, branch: nil, error:)
    _stdout, stderr, status = validate(current, previous, branch)
    refute status.success?
    assert_match error, stderr
  end
end
