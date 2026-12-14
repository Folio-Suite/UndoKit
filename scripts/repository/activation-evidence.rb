# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

module RepositorySettings
  class ActivationEvidence
    def initialize(api, repository_id)
      @api = api
      @repository_id = repository_id
    end

    def branch_rules(run_ids, branches, check)
      context = check.fetch('context')
      evidence = run_ids.map { |id| passing_run(id, check) }
      covered = evidence.flat_map { |run| run.fetch('branches') }.uniq
      blockers = if (branches - covered).empty?
                   []
                 else
                   ["Supply passing #{context} PR runs for #{branches.join(' and ')} before activating branch rules."]
                 end
      [evidence, blockers]
    end

    def immutable_releases(path)
      unless path
        return [[], ['Supply the verified five-asset draft rehearsal before enabling immutable releases.']]
      end

      contents = File.binread(path)
      report = JSON.parse(contents)
      version = report.fetch('version')
      build = report.fetch('buildNumber')
      unless report.fetch('schemaVersion') == 1 && report.fetch('repository') == REPOSITORY &&
             report.fetch('draftVerification') == 'passed' && report.fetch('publicationSimulated') == true &&
             ReleaseLines::VERSION === version && ReleaseLines::BUILD === build
        raise Error, 'The rehearsal must record successful draft verification and simulated publication for UndoKit.'
      end

      archive = "UndoKit-#{version}-build#{build}.xcframework.zip"
      manifest_name = "UndoKit-#{version}-manifest.json"
      qualification_name = "UndoKit-#{version}-qualification.json"
      documentation_name = "UndoKit-#{version}-documentation.tar.gz"
      assets = report.fetch('assets')
      expected = [archive, 'SHA256SUMS', manifest_name, qualification_name, documentation_name]
      unless assets.is_a?(Hash) && assets.keys.sort == expected.sort
        raise Error, 'The draft rehearsal must identify exactly the five expected UndoKit release assets.'
      end

      directory = File.dirname(path)
      assets.each do |name, digest|
        asset = File.join(directory, name)
        unless digest.is_a?(String) && /\A[0-9a-f]{64}\z/.match?(digest) && File.file?(asset) &&
               !File.symlink?(asset) && File.size(asset).positive? && Digest::SHA256.file(asset).hexdigest == digest
          raise Error, "Draft rehearsal asset changed or is missing: #{name}"
        end
      end
      manifest = JSON.parse(File.read(File.join(directory, manifest_name)))
      unless File.read(File.join(directory, 'SHA256SUMS')) == "#{assets.fetch(archive)}  #{archive}\n" &&
             manifest.values_at('releaseVersion', 'frameworkBuildNumber', 'archivePath', 'archiveSHA256') ==
               [version, build, archive, assets.fetch(archive)]
        raise Error, 'The draft rehearsal manifest or checksum sidecar does not identify the framework archive.'
      end

      verify_archives(File.join(directory, archive), File.join(directory, documentation_name))
      qualification = JSON.parse(File.read(File.join(directory, qualification_name)))
      verify_qualification(qualification, version, build, assets.fetch(archive), assets.fetch(manifest_name))

      [[report.merge('reportSHA256' => Digest::SHA256.hexdigest(contents))], []]
    end

    private

    def verify_archives(framework, documentation)
      framework_name = 'framework ZIP'
      archive_output(%w[unzip -tqq], framework, framework_name)
      framework_entries = archive_output(%w[unzip -Z1], framework, framework_name).lines(chomp: true)
      unless framework_entries.include?('UndoKit.xcframework/Info.plist')
        raise Error, 'Draft rehearsal framework ZIP is missing the XCFramework Info.plist.'
      end

      documentation_name = 'documentation archive'
      archive_output(%w[gzip -t], documentation, documentation_name)
      documentation_entries = archive_output(%w[tar -tzf], documentation, documentation_name).lines(chomp: true)
      unless (%w[manifest.json producer.json site/index.html] - documentation_entries).empty? &&
             documentation_entries.any? { |entry| entry.start_with?('archive/') && entry != 'archive/' }
        raise Error, 'Draft rehearsal documentation archive is missing its manifest, producer, DocC archive or site.'
      end
    end

    def archive_output(command, path, description)
      environment = {
        'UNZIP' => nil, 'UNZIPOPT' => nil, 'ZIPINFO' => nil, 'ZIPINFOOPT' => nil, 'GZIP' => nil, 'TAR_OPTIONS' => nil
      }
      stdout, _, status = Open3.capture3(environment, *command, path)
      raise Error, "Draft rehearsal #{description} failed the archive integrity check." unless status.success?

      stdout
    rescue Errno::ENOENT
      raise Error, "Install #{command.first} to verify the draft rehearsal #{description}."
    end

    def verify_qualification(qualification, version, build, archive_sha, manifest_sha)
      recorded = qualification.is_a?(Hash) && qualification.values_at('schemaVersion', 'mode', 'result') == [1, 'simulated', 'passed']
      checks = qualification['checks'] if recorded
      # The publication fixture retains the original qualification bytes. The
      # compact settings fixture records only the simulated draft checks.
      if checks.is_a?(Array)
        identity = qualification.fetch('candidate')
        valid = recovery_checks?(qualification, checks)
      elsif checks.is_a?(Hash)
        identity = qualification
        valid = !checks.empty? && checks.all? { |name, result| !name.strip.empty? && result == 'passed' }
      end
      fields = %w[releaseVersion frameworkBuildNumber archiveSHA256 manifestSHA256]
      unless valid && identity.is_a?(Hash) && identity.values_at(*fields) == [version, build, archive_sha, manifest_sha]
        raise Error, 'Draft rehearsal simulated qualification must identify the exact version, build, manifest and archive and record passing checks.'
      end
    end

    def recovery_checks?(qualification, checks)
      require_relative '../release/qualification-policy'
      return false unless qualification['readyForApproval'] == true && qualification['profile'] == 'recovery-patch'
      return false unless checks.all? { |check| check.is_a?(Hash) && check['check'].is_a?(String) }

      policy = QualificationPolicy.checks('recovery-patch')
      by_name = checks.to_h { |check| [check.fetch('check'), check] }
      checks.size == by_name.size && by_name.keys.sort == policy.map { |rule| rule.fetch('check') }.sort &&
        policy.all? { |rule| !rule['required'] || by_name.fetch(rule.fetch('check'))['status'] == 'passed' }
    end

    def passing_run(id, check)
      unless id.is_a?(Integer) && id.positive?
        raise Error, 'Use positive GitHub Actions run IDs for branch activation evidence.'
      end

      endpoint = "#{REPO_PATH}/actions/runs/#{id}"
      run = @api.read(endpoint)
      unless run.fetch('id') == id && run.dig('repository', 'id') == @repository_id &&
             run.fetch('path').partition('@').first == '.github/workflows/ci.yml' && run.fetch('event') == 'pull_request' &&
             run.fetch('status') == 'completed' && run.fetch('conclusion') == 'success'
        raise Error, "CI run #{id} must be a successful UndoKit CI pull request workflow run."
      end

      attempt = run.fetch('run_attempt')
      raise Error, "Cannot verify the attempt for CI run #{id}." unless attempt.is_a?(Integer) && attempt.positive?
      sha = run.fetch('head_sha')
      raise Error, "Cannot verify the head of CI run #{id}." unless /\A[0-9a-f]{40}\z/ === sha

      jobs = @api.list("#{endpoint}/attempts/#{attempt}/jobs?per_page=100", field: 'jobs')
      aggregate = jobs.select { |job| job.fetch('name') == check.fetch('context') }
      job = aggregate.first
      unless aggregate.length == 1 && job['run_id'] == id && job['run_attempt'] == attempt &&
             job['head_sha'] == sha && job.fetch('status') == 'completed' && job.fetch('conclusion') == 'success'
        raise Error, "CI run #{id} must contain one successful #{check.fetch('context')} job."
      end

      check_path = job.fetch('check_run_url')[%r{\Ahttps://api\.github\.com/(#{REPO_PATH}/check-runs/[1-9]\d*)\z}, 1]
      raise Error, "Cannot verify the check run for CI run #{id}." unless check_path

      result = @api.read(check_path)
      unless result['head_sha'] == sha && result.fetch('name') == check.fetch('context') &&
             result.dig('app', 'id') == check.fetch('integration_id') &&
             result.dig('app', 'slug') == 'github-actions' && result.fetch('status') == 'completed' &&
             result.fetch('conclusion') == 'success'
        raise Error, "CI run #{id} must report the required check from the GitHub Actions app."
      end

      prs = run.fetch('pull_requests')
      prs = merged_prs(run) if prs.empty?
      pr = prs.first if prs.size == 1
      number = run.fetch('path')[%r{@refs/pull/(\d+)/}, 1]
      pr = nil if number && pr && pr['number'] != number.to_i
      # A run's linked PR can already describe a later revision.
      branch = pr.dig('base', 'ref') if pr && matching_pr?(run, pr)
      {
        'runID' => id, 'runAttempt' => attempt, 'headSHA' => sha,
        'checkRunURL' => job.fetch('check_run_url'), 'branches' => [branch].compact
      }
    end

    def matching_pr?(run, pr)
      repo = run.dig('head_repository', 'id')
      repo.is_a?(Integer) && pr.dig('head', 'repo', 'id') == repo &&
        pr.dig('head', 'sha') == run.fetch('head_sha') && pr.dig('head', 'ref') == run.fetch('head_branch') &&
        pr.dig('base', 'repo', 'id') == @repository_id
    end

    # The run can lose its PR association after merge. Only recover evidence
    # for an internal branch whose exact head uniquely identifies a merged PR.
    def merged_prs(run)
      sha = run.fetch('head_sha')
      return [] unless run.dig('head_repository', 'id') == @repository_id

      matches = @api.list("#{REPO_PATH}/commits/#{sha}/pulls?per_page=100").select do |pr|
        matching_pr?(run, pr)
      end
      matches.size == 1 && matches.first['merged_at'] ? matches : []
    end
  end
end
