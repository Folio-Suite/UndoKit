# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'minitest/autorun'
require 'tmpdir'
require 'yaml'
require_relative 'preflight'

class PreflightTest < Minitest::Test
  def setup
    @directory = Dir.mktmpdir
    @responses = File.join(@directory, 'responses')
    @cli = File.join(@directory, 'gh')
    File.write(@cli, <<~'RUBY')
      #!/usr/bin/env ruby
      require 'json'
      File.open(__FILE__ + '.log', 'a') { |log| log.puts ARGV.join(' ') }
      responses = JSON.parse(File.read(File.join(__dir__, 'responses')))
      case ARGV.first
      when 'api'
        puts JSON.generate(responses.fetch(ARGV.last.sub('repos/Folio-Suite/UndoKit', '')))
      when 'workflow'
        abort responses.fetch('failure') if responses.key?('failure')
        puts 'https://github.com/Folio-Suite/UndoKit/actions/runs/42'
      when 'run'
        exit 0
      else
        abort
      end
    RUBY
    File.chmod(0755, @cli)
    @sha = 'a' * 40
    @run = {'id' => 42, 'run_attempt' => 2, 'head_branch' => 'main', 'head_sha' => @sha, 'event' => 'workflow_dispatch',
            'path' => '.github/workflows/ci.yml', 'status' => 'completed', 'conclusion' => 'success'}
    @jobs = ['classify', 'maintenance', 'ios', 'package (Debug)', 'package (Release)', 'docc', 'guides', 'UndoKit CI'].map do |name|
      {'name' => name, 'run_id' => 42, 'run_attempt' => 2, 'head_sha' => @sha, 'status' => 'completed', 'conclusion' => 'success'}
    end
    @data = {
      '' => {'full_name' => 'Folio-Suite/UndoKit'},
      '/branches?per_page=100' => [[{'name' => 'main', 'commit' => {'sha' => @sha}}]],
      "/actions/workflows/ci.yml/runs?head_sha=#{@sha}&per_page=100" => [{'workflow_runs' => []}],
      '/actions/runs/42' => @run,
      '/actions/runs/42/attempts/2/jobs?per_page=100' => [{'jobs' => @jobs}]
    }
  end

  def test_candidate_requires_one_complete_attempt_including_documentation
    @jobs.first['run_attempt'] = 1
    assert_raises(ArgumentError) { adapter.ensure_ci(branch: 'main', commit: @sha) }
    @jobs.first['run_attempt'] = 2
    @jobs << @jobs.first.dup
    assert_raises(ArgumentError) { adapter.ensure_ci(branch: 'main', commit: @sha) }
    @jobs.pop
    @jobs.find { |job| job['name'] == 'guides' }['conclusion'] = 'skipped'
    assert_raises(ArgumentError) { adapter.ensure_ci(branch: 'main', commit: @sha) }
    @jobs.find { |job| job['name'] == 'guides' }['conclusion'] = 'success'
    assert_equal 2, adapter.ensure_ci(branch: 'main', commit: @sha).fetch('runAttempt')
  end

  def teardown
    FileUtils.remove_entry(@directory)
  end

  def adapter
    File.write(@responses, JSON.generate(@data))
    ReleasePreflight.new(gh: @cli)
  end

  def test_dispatch_requires_full_success_on_the_selected_head
    @run['path'] += '@main'
    assert adapter.ensure_ci(branch: 'main', commit: @sha).fetch('full')
    assert_includes File.read(@cli + '.log'), "--ref main -f candidate=#{@sha}"
    @jobs.pop
    assert_raises(ArgumentError) { adapter.ensure_ci(branch: 'main', commit: @sha) }
    @run['head_sha'] = 'b' * 40
    assert_raises(ArgumentError) { adapter.ensure_ci(branch: 'main', commit: @sha) }
  end

  def test_dispatch_errors_preserve_diagnostics_without_raw_credentials
    @data['failure'] = 'gh: API rate limit exceeded (HTTP 403) Authorization: secret'
    error = assert_raises(ArgumentError) { adapter.ensure_ci(branch: 'main', commit: @sha) }
    assert_includes error.message, 'HTTP 403'
    assert_includes error.message, 'rate limit'
    refute_includes error.message, 'secret'
  end

  def test_candidate_checks_cover_the_workflow_including_both_package_jobs
    jobs = YAML.load_file(File.expand_path('../../.github/workflows/ci.yml', __dir__)).fetch('jobs')
    names = jobs.flat_map do |name, job|
      next [] if %w[records prose].include?(name)

      label = job.fetch('name', name)
      configs = job.dig('strategy', 'matrix', 'configuration')
      configs ? configs.map { |config| "#{label} (#{config})" } : [label]
    end
    assert_equal names.sort, ReleasePreflight::REQUIRED.sort
  end

  def test_a_maintenance_dispatch_also_requires_records_in_the_same_attempt
    branch = 'maintenance/1.0'
    @run['head_branch'] = branch
    @data['/branches?per_page=100'].first.first['name'] = branch
    assert_raises(ArgumentError) { adapter.ensure_ci(branch: branch, commit: @sha) }
    @jobs << @jobs.first.merge('name' => 'records', 'run_attempt' => 1)
    assert_raises(ArgumentError) { adapter.ensure_ci(branch: branch, commit: @sha) }
    @jobs.last['run_attempt'] = 2
    assert adapter.ensure_ci(branch: branch, commit: @sha).fetch('full')
  end

  def test_even_a_complete_pr_or_push_is_not_a_candidate_dispatch
    @data['/actions/runs/41/attempts/2/jobs?per_page=100'] = [{'jobs' => @jobs.map { |job| job.merge('run_id' => 41) }}]
    %w[pull_request push].each do |event|
      @data["/actions/workflows/ci.yml/runs?head_sha=#{@sha}&per_page=100"].first['workflow_runs'] =
        [@run.merge('id' => 41, 'event' => event)]
      assert_equal 42, adapter.ensure_ci(branch: 'main', commit: @sha).fetch('id')
    end
  end

  def test_read_only_inventory_and_publication_blockers
    git = lambda do |*args|
      output, status = Open3.capture2e('git', '-C', @directory, '-c', 'user.name=Fixture',
        '-c', 'user.email=test@example.invalid', '-c', 'commit.gpgsign=false', '-c', 'tag.gpgsign=false', *args)
      raise output unless status.success?
      output.strip
    end
    git.call('init', '-q')
    File.write(File.join(@directory, 'Project.xcconfig'), "MARKETING_VERSION = 1.0.0\nCURRENT_PROJECT_VERSION = 5\n")
    git.call('add', 'Project.xcconfig')
    git.call('commit', '-qm', 'fixture')
    git.call('tag', '-a', '1.0.0', '-m', 'release')
    @data['/git/matching-refs/tags/?per_page=100'] = [
      [{'ref' => 'refs/tags/1.0.0', 'object' => {'sha' => git.call('rev-parse', 'refs/tags/1.0.0')}}],
      [{'ref' => 'refs/tags/1.1.0', 'object' => {'sha' => @sha}}]
    ]
    @data['/releases/latest'] = {'id' => 1}
    asset = {'name' => 'UndoKit-1.0.0-build5.xcframework.zip', 'digest' => "sha256:#{'b' * 64}"}
    @data['/releases?per_page=100'] = [[{'id' => 1, 'draft' => false, 'prerelease' => false,
                                      'tag_name' => '1.0.0', 'assets' => [asset]}]]
    @data['/milestones?state=open&per_page=100'] = [[{'title' => '1.1.0', 'number' => 3, 'id' => 4}]]
    @data['/issues?milestone=3&state=open&labels=release-blocker&per_page=100'] = [[{'number' => 77}]]
    args = {branch: 'main', commit: @sha, version: '1.1.0', source: @directory}
    result = adapter.snapshot(**args)
    assert_equal '5', result.fetch('inventory').fetch('published').first.fetch('frameworkBuildNumber')
    assert_includes result.fetch('blockers').join, '#77'
    assert_includes result.fetch('blockers').join, 'tag'
    assert File.readlines(@cli + '.log').all? { |line| line.start_with?('api ') }
    issues = @data.keys.find { |path| path.start_with?('/issues?') }
    @data[issues] = []
    assert_raises(ArgumentError) { adapter.snapshot(**args) }
    @data[issues] = [[]]
    retry_args = args.merge(publication_tag: @sha)
    assert_includes adapter.snapshot(**retry_args)['blockers'].join, 'tag'
    @data['/git/matching-refs/tags/?per_page=100'].last.first['object']['type'] = 'tag'
    assert_empty adapter.snapshot(**retry_args)['blockers']
    assert_includes adapter.snapshot(**args.merge(publication_tag: 'c' * 40))['blockers'].join, 'tag'
    asset.delete('digest')
    assert_raises(ArgumentError) { adapter.snapshot(**args) }
  end
end
