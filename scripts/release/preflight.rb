# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'json'
require 'open3'
require 'time'

class ReleasePreflight
  REPO = 'Folio-Suite/UndoKit'
  REQUIRED = ['classify', 'maintenance', 'ios', 'package (Debug)', 'package (Release)',
              'docc', 'guides', 'UndoKit CI'].freeze

  def initialize(gh: 'gh')
    @gh = gh
  end

  def ensure_ci(branch:, commit:)
    raise ArgumentError, 'remote branch moved before CI' unless tips[branch] == commit

    run = latest(branch, commit)
    return run if run && run['full']

    if run && run['status'] != 'completed'
      proof = watch(run.fetch('id'), branch, commit)
      return proof if proof['full']
      raise ArgumentError, 'remote branch moved while waiting for CI' unless tips[branch] == commit
    end

    result = github('workflow', 'run', 'ci.yml', '--repo', REPO, '--ref', branch, '-f', "candidate=#{commit}")
    id = result[%r{https://github\.com/Folio-Suite/UndoKit/actions/runs/(\d+)}, 1]
    raise ArgumentError, 'CI dispatch returned no run URL. Inspect Actions before resuming.' unless id

    proof = watch(id, branch, commit)
    raise ArgumentError, 'full CI did not pass on the selected branch and commit' unless proof['full']

    proof
  end

  def snapshot(branch:, commit:, version:, source:, publication_tag: nil)
    heads = tips
    blockers = []
    blockers << "remote #{branch} does not point to #{commit}" unless heads[branch] == commit
    tags = {}
    pages('git/matching-refs/tags/?per_page=100').each do |row|
      ref = row.fetch('ref')
      raise ArgumentError, 'ambiguous remote tags' if tags.key?(ref)

      object = row.fetch('object')
      tags[ref] = object.fetch('sha')
      next unless ref == "refs/tags/#{version}"
      next if publication_tag && object['type'] == 'tag' && tags[ref] == publication_tag

      blockers << "remote tag #{version} already exists"
    end
    milestone = check_milestone(version, blockers)
    latest_id = api('releases/latest').fetch('id')
    published = []
    releases = pages('releases?per_page=100').map do |row|
      tag = row.fetch('tag_name')
      raise ArgumentError, 'invalid release tag' unless /\A\d+\.\d+\.\d+\z/ === tag
      published << identity(source, tags, tag, row) unless row.fetch('draft')
      {'tagName' => tag, 'isDraft' => row.fetch('draft'), 'isPrerelease' => row.fetch('prerelease'),
       'isLatest' => row.fetch('id') == latest_id}
    end
    raise ArgumentError, 'missing latest published release' unless releases.any? { |row| row['isLatest'] && !row['isDraft'] }

    inventory = {'schemaVersion' => 1, 'repository' => REPO, 'observedAtUTC' => Time.now.utc.iso8601,
                 'evidence' => "https://github.com/#{REPO}/releases", 'published' => published.sort_by { |row| row['version'] }}
    {'branchTips' => heads, 'milestone' => milestone, 'blockers' => blockers,
     'releases' => releases, 'inventory' => inventory, 'ci' => latest(branch, commit)}
  rescue KeyError, TypeError, NoMethodError => error
    raise ArgumentError, "incomplete GitHub evidence (#{error.class})"
  end

  private

  def watch(id, branch, commit)
    github('run', 'watch', id.to_s, '--repo', REPO, '--exit-status', '--interval', '30')
    proof = evidence(api("actions/runs/#{id}"), branch, commit)
    unless proof && proof['id'].to_s == id.to_s && proof['status'] == 'completed' && proof['conclusion'] == 'success'
      raise ArgumentError, "verify CI run #{id} for #{branch} at #{commit}"
    end
    proof
  end

  def check_milestone(version, blockers)
    matches = pages('milestones?state=open&per_page=100').select { |row| row.fetch('title') == version }
    unless matches.size == 1
      blockers << "expected one open milestone for #{version}"
      return
    end
    milestone = matches.first
    number = Integer(milestone.fetch('number'))
    pages("issues?milestone=#{number}&state=open&labels=release-blocker&per_page=100").each do |issue|
      blockers << "open release blocker ##{issue.fetch('number')} for #{version}"
    end
    {'id' => milestone.fetch('id'), 'title' => version}
  end

  def identity(source, tags, tag, release)
    ref = "refs/tags/#{tag}"
    git = lambda do |*args|
      out, _, status = Open3.capture3('git', '--no-replace-objects', '-C', source, *args)
      raise ArgumentError, "fetch and verify published tag #{tag}" unless status.success?
      out.strip
    end
    unless git.call('rev-parse', '--verify', ref) == tags[ref]
      raise ArgumentError, "remote and local published tag #{tag} disagree"
    end
    sha = git.call('rev-parse', '--verify', "#{ref}^{commit}")
    config = git.call('show', "#{sha}:Project.xcconfig")
    builds = config.scan(/^CURRENT_PROJECT_VERSION[ \t]*=[ \t]*([1-9]\d*)[ \t]*$/).flatten
    versions = config.scan(/^MARKETING_VERSION[ \t]*=[ \t]*(\S+)[ \t]*$/).flatten
    raise ArgumentError, "invalid published configuration for #{tag}" unless builds.size == 1 && versions == [tag]

    row = {'version' => tag, 'sourceCommit' => sha, 'frameworkBuildNumber' => builds.first}
    archives = release.fetch('assets').select { |asset| asset.fetch('name').end_with?('.xcframework.zip') }
    if tag == '0.1.0' && archives.empty?
      return row.merge('installationRoute' => 'source-only', 'archiveSHA256' => nil, 'tag' => tag,
                       'evidence' => "https://github.com/#{REPO}/releases/tag/#{tag}")
    end
    expected = "UndoKit-#{tag}-build#{builds.first}.xcframework.zip"
    unless archives.size == 1 && archives.first['name'] == expected &&
           /\Asha256:[0-9a-f]{64}\z/ === archives.first['digest']
      raise ArgumentError, "verify the published archive and digest for #{tag}"
    end
    row.merge('archiveSHA256' => archives.first['digest'].split(':').last)
  end

  def github(*args)
    output, error, status = Open3.capture3({'GH_HOST' => 'github.com', 'GH_DEBUG' => nil}, @gh, *args)
    unless status.success?
      # Persist useful failure details without copying raw authentication or HTTP traces.
      reason = error[/rate limit exceeded|resource not accessible|authentication required|not found|timed out|connection refused/i]
      details = [status.to_s, error[/HTTP \d{3}/], reason].compact.join(', ')
      raise ArgumentError, "cannot verify gh #{args.join(' ')} (#{details})"
    end

    output
  end

  def api(path = '', paginate: false)
    flags = paginate ? %w[--paginate --slurp] : []
    endpoint = "repos/#{REPO}"
    endpoint += "/#{path}" unless path.empty?
    JSON.parse(github('api', '--hostname', 'github.com', *flags, endpoint))
  rescue JSON::ParserError
    raise ArgumentError, "invalid GitHub response for #{endpoint}"
  end

  def pages(path, field = nil)
    responses = api(path, paginate: true)
    raise ArgumentError, "missing GitHub page for #{path}" unless responses.is_a?(Array) && !responses.empty?

    responses.flat_map do |page|
      rows = field ? page.fetch(field) : page
      raise ArgumentError, "invalid page for #{path}" unless rows.is_a?(Array)

      rows
    end
  end

  def tips
    raise ArgumentError, 'wrong GitHub repository' unless api.fetch('full_name') == REPO

    pages('branches?per_page=100').each_with_object({}) do |row, result|
      name = row.fetch('name')
      result[name] = row.fetch('commit').fetch('sha') if name == 'main' || name.start_with?('maintenance/')
    end
  end

  def latest(branch, commit)
    runs = pages("actions/workflows/ci.yml/runs?head_sha=#{commit}&per_page=100", 'workflow_runs')
    run = runs.select { |row| matches?(row, branch, commit) }.max_by { |row| row.fetch('id') }
    evidence(run, branch, commit) if run
  end

  def matches?(run, branch, commit)
    workflow = '.github/workflows/ci.yml'
    paths = [workflow, "#{workflow}@#{branch}", "#{workflow}@refs/heads/#{branch}", "#{workflow}@#{commit}"]
    run['head_branch'] == branch && run['head_sha'] == commit &&
      paths.include?(run['path']) && run['event'] == 'workflow_dispatch'
  end

  def evidence(run, branch, commit)
    return unless matches?(run, branch, commit)

    id = Integer(run.fetch('id'))
    attempt = run['run_attempt']
    raise ArgumentError, "CI run #{id} has no valid attempt" unless attempt.is_a?(Integer) && attempt.positive?

    full = false
    if run['status'] == 'completed' && run['conclusion'] == 'success'
      jobs = pages("actions/runs/#{id}/attempts/#{attempt}/jobs?per_page=100", 'jobs').group_by { |job| job['name'] }
      required = branch == 'main' ? REQUIRED : REQUIRED + ['records']
      full = required.all? do |name|
        matches = jobs.fetch(name, [])
        job = matches.first
        matches.size == 1 && job['status'] == 'completed' && job['conclusion'] == 'success' &&
          job['run_id'] == id && job['run_attempt'] == attempt && job['head_sha'] == commit
      end
    end
    {'id' => id, 'runAttempt' => attempt, 'headSha' => commit, 'headBranch' => branch, 'status' => run.fetch('status'),
     'conclusion' => run['conclusion'], 'full' => full}
  end
end
