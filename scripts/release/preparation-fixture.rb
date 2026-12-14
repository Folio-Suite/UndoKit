# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require_relative 'fixture'

module PreparationFixture
  include CandidateFixture

  def preparation_fixture(directory, full_ci: true, published: ['0.1.0', '8'], candidate: ['0.2.0', '9'])
    options = fixture(directory)
    published_version, published_build = published
    candidate_version, candidate_build = candidate
    supported_line = published_version.rpartition('.').first
    development_line = candidate_version.rpartition('.').first
    maintenance_branch = "maintenance/#{supported_line}"
    source = options.fetch(:source)
    git(options, 'remote', 'add', 'origin', 'https://github.com/Folio-Suite/UndoKit.git')
    git(options, 'branch', '-M', 'main')
    config = File.join(source, 'Project.xcconfig')
    File.write(config, "MARKETING_VERSION = #{published_version}\nCURRENT_PROJECT_VERSION = #{published_build}\n")
    git_commit(options, 'Published release')
    published = git(options, 'rev-parse', 'HEAD')
    git(options, '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'tag', '-am', 'Published fixture', published_version)
    git(options, 'update-ref', "refs/remotes/origin/#{maintenance_branch}", published)

    File.write(config, "MARKETING_VERSION = #{candidate_version}\nCURRENT_PROJECT_VERSION = #{candidate_build}\n")
    registry = File.join(source, '.github', 'repository', 'release-lines.json')
    FileUtils.mkdir_p(File.dirname(registry))
    File.write(registry, JSON.generate(schemaVersion: 1, lines: [
      {line: supported_line, branch: maintenance_branch, state: 'supported', targetVersion: "#{supported_line}.1",
       startCommit: published, publishedVersion: published_version, publishedBuild: published_build},
      {line: development_line, branch: 'main', state: 'development', targetVersion: candidate_version}
    ]))
    git_commit(options, 'Candidate')
    options[:commit] = git(options, 'rev-parse', 'HEAD')
    git(options, 'update-ref', 'refs/remotes/origin/main', options[:commit])

    tooling = File.join(directory, 'tooling')
    FileUtils.mkdir_p(tooling)
    FileUtils.cp_r(File.expand_path('..', __dir__), tooling)
    options[:command] = File.join(tooling, 'scripts', 'release', 'prepare.rb')
    File.write(File.join(File.dirname(options[:command]), 'preflight.rb'), <<~'RUBY')
      require 'json'
      class ReleasePreflight
        def snapshot(branch:, commit:, version:, source:, publication_tag: nil)
          JSON.parse(File.read(ENV.fetch('UNDOKIT_PREFLIGHT_FIXTURE')))
        end

        def ensure_ci(branch:, commit:)
          abort 'fixture must never dispatch CI'
        end
      end
    RUBY
    snapshot_path = File.join(directory, 'github.json')
    File.write(snapshot_path, JSON.generate(
      branchTips: {'main' => options[:commit], maintenance_branch => published},
      milestone: {id: 14, title: candidate_version}, blockers: [],
      releases: [{tagName: published_version, isDraft: false, isPrerelease: false, isLatest: true}],
      inventory: {schemaVersion: 1, repository: 'Folio-Suite/UndoKit', observedAtUTC: '2026-10-15T00:00:00Z',
                  evidence: 'synthetic fixture', published: [
                    {version: published_version, frameworkBuildNumber: published_build, sourceCommit: published,
                     archiveSHA256: 'a' * 64}
                  ]},
      ci: {status: 'completed', conclusion: 'success', id: 1234, runAttempt: 1, headSha: options[:commit],
           headBranch: 'main', full: full_ci}
    ))
    File.write(File.join(directory, 'reviews.json'), JSON.generate(schemaVersion: 1, results: [], amendments: []))
    artifacts(options)
    if candidate_version != options.fetch(:version)
      options.merge!(version: candidate_version, build_number: candidate_build)
      options.delete(:assembly)
      match_documentation_identity(options)
    end
    inventory = JSON.parse(File.read(snapshot_path)).fetch('inventory')
    inventory.delete('observedAtUTC')
    options[:reviewed_inventory] = Digest::SHA256.hexdigest(JSON.generate(inventory))
    [options, boundary_tools(directory).merge('UNDOKIT_PREFLIGHT_FIXTURE' => snapshot_path)]
  end

  def match_documentation_identity(options)
    docs = options.fetch(:docs)
    producer_path = File.join(docs, 'producer.json')
    producer = JSON.parse(File.read(producer_path)).merge('sourceCommit' => options.fetch(:commit))
    File.write(producer_path, JSON.generate(producer))
    manifest_path = File.join(docs, 'manifest.json')
    manifest = JSON.parse(File.read(manifest_path)).merge(
      'sourceCommit' => options.fetch(:commit), 'producerSHA256' => Digest::SHA256.file(producer_path).hexdigest,
      'version' => options.fetch(:version), 'basePath' => "/UndoKit/versions/#{options.fetch(:version)}/"
    )
    File.write(manifest_path, JSON.generate(manifest))
  end

  def git_commit(options, message)
    git(options, 'add', '.')
    git(options, '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'commit', '-qm', message)
  end

  def git(options, *arguments)
    output, status = Open3.capture2e('git', '-C', options.fetch(:source), *arguments)
    raise output unless status.success?

    output.strip
  end

  def prepare_command(command, options, state, environment = {})
    runner = [RbConfig.ruby, options.fetch(:command, File.join(__dir__, %q[prepare.rb])), command, '--state', state]
    return Open3.capture2e(environment, *runner) if command == 'resume'

    flags = %i[source commit version build_number publisher_approval].flat_map do |key|
      ["--#{key.to_s.tr('_', '-')}", options.fetch(key)]
    end
    flags += ['--reviewed-inventory', options.fetch(:reviewed_inventory)] if command == 'prepare'
    flags += ['--docs', options[:docs]] if options[:command]
    flags += ['--assembly', options[:assembly]] if options[:command] && options[:assembly]
    Open3.capture2e(environment, *runner, *flags, '--branch', options.fetch(:branch, 'main'),
                   '--reviews', File.join(File.dirname(state), 'reviews.json'))
  end
end
