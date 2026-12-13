# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require 'json'
require_relative 'fixture'
require_relative 'candidate'

class ReleasePreparationTest < Minitest::Test
  include CandidateFixture

  COMMAND = File.expand_path('prepare.rb', __dir__)

  def test_preview_rejects_a_wrong_checkout_without_creating_state
    Dir.mktmpdir('undokit-preparation-test-') do |directory|
      options = fixture(directory)
      git(options, 'checkout', '-qb', 'unrelated')
      state = File.join(directory, 'preparation')
      output, status = prepare_command('preview', options, state)

      refute status.success?
      assert_includes JSON.parse(output).fetch('blockers').join, 'checkout branch must be main'
      refute File.exist?(state)
    end
  end

  def test_preview_reports_when_full_ci_is_required_without_dispatching
    Dir.mktmpdir('undokit-preparation-test-') do |directory|
      options, environment = preparation_fixture(directory, full_ci: false)
      state = File.join(directory, 'preparation')
      output, status = prepare_command('preview', options, state, environment)

      refute status.success?
      report = JSON.parse(output)
      assert_equal ['full CI is required for the selected branch and commit'], report.fetch('blockers')
      assert_equal 'required', report.dig('ci', 'status')
      refute File.exist?(state)
    end
  end

  def test_prepare_refuses_changes_to_the_reviewed_published_inventory
    Dir.mktmpdir('undokit-preparation-test-') do |directory|
      options, environment = preparation_fixture(directory)
      state = File.join(directory, 'preparation')
      output, status = prepare_command('preview', options, state, environment)
      assert status.success?, output
      result = JSON.parse(output)
      assert_equal '8', result.fetch('inventory').fetch('published').first.fetch('frameworkBuildNumber')
      options[:reviewed_inventory] = result.fetch('inventoryDigest')
      path = environment.fetch('UNDOKIT_PREFLIGHT_FIXTURE')
      snapshot = JSON.parse(File.read(path))
      snapshot.fetch('inventory').fetch('published').first['archiveSHA256'] = 'b' * 64
      File.write(path, JSON.generate(snapshot))
      output, status = prepare_command('prepare', options, state, environment)
      refute status.success?
      assert_includes JSON.parse(output).fetch('blockers').join, 'reviewed inventory'
      assert_empty Dir.glob(File.join(state, 'signing-*'))
    end
  end

  def test_preview_requires_the_published_build_to_be_reproducible_from_the_commit
    Dir.mktmpdir('undokit-preparation-test-') do |directory|
      options, environment = preparation_fixture(directory)
      options[:build_number] = '10'
      options.delete(:assembly)
      output, status = prepare_command('preview', options, File.join(directory, 'state'), environment)
      refute status.success?
      assert_includes JSON.parse(output).fetch('blockers').join, 'CURRENT_PROJECT_VERSION'
    end
  end

  def test_prepare_retains_the_verifier_checked_zip_manifest_and_documentation
    Dir.mktmpdir('undokit-preparation-test-') do |directory|
      options, environment = preparation_fixture(directory)
      state = File.join(directory, 'preparation')
      output, status = prepare_command('prepare', options, state, environment)

      assert status.success?, output
      result = JSON.parse(output)
      candidate = result.fetch('candidate')
      manifest_path = File.join(candidate, 'manifest.json')
      manifest = JSON.parse(File.read(manifest_path))
      assert_equal options.fetch(:commit), manifest.fetch('sourceCommit')
      assert_equal 'not-yet-qualified', manifest.fetch('qualificationStatus')
      assert_equal Digest::SHA256.file(manifest_path).hexdigest, result.fetch('manifestSHA256')
      assert_equal manifest.fetch('archiveSHA256'), Digest::SHA256.file(File.join(candidate, manifest.fetch('archivePath'))).hexdigest
      assert_equal File.binread(File.join(options[:docs], 'manifest.json')),
                   File.binread(File.join(candidate, 'inputs', 'documentation', 'manifest.json'))
      verification, verified = Open3.capture2e(environment, RbConfig.ruby, File.join(File.dirname(COMMAND), 'candidate.rb'),
                                              'verify', '--candidate', candidate)
      assert verified.success?, verification
      assert_includes verification, manifest.fetch('candidateID')
    end
  end

  def test_resume_after_final_verification_failure_keeps_the_original_candidate_bytes
    Dir.mktmpdir('undokit-preparation-test-') do |directory|
      options, environment = preparation_fixture(directory)
      control_verification(environment)
      state = File.join(directory, 'preparation')
      failure_env = environment.merge('UNDOKIT_FAIL_FINAL_VERIFICATION' => '1')
      output, status = prepare_command('prepare', options, state, failure_env)

      refute status.success?, output
      assert_equal 'verification', JSON.parse(output).fetch('phase')
      recorded = JSON.parse(File.read(File.join(state, 'state.json')))
      candidate = recorded.fetch('candidate')
      assert File.file?(recorded.fetch('failures').last.fetch('error')[%r{(/[^\n]+command.log)}, 1])
      tree = UndoKitCandidate.safe_tree!(candidate.fetch('path'))
      snapshot_path = environment.fetch('UNDOKIT_PREFLIGHT_FIXTURE')
      snapshot = JSON.parse(File.read(snapshot_path))
      snapshot.fetch('inventory')['observedAtUTC'] = '2026-10-15T01:00:00Z'
      snapshot.fetch('ci')['id'] += 1
      File.write(snapshot_path, JSON.generate(snapshot))
      output, status = prepare_command('resume', options, state, environment)

      assert status.success?, output
      result = JSON.parse(output)
      assert_equal candidate.fetch('manifestSHA256'), result.fetch('manifestSHA256')
      assert_equal snapshot.fetch('ci').fetch('id'), result.fetch('ci').fetch('id')
      assert_equal tree, UndoKitCandidate.safe_tree!(candidate.fetch('path'))
      assert_equal "signed\n", File.read(File.join(directory, 'sign-count'))

      archive = File.join(candidate.fetch('path'), JSON.parse(File.read(File.join(candidate.fetch('path'), 'manifest.json'))).fetch('archivePath'))
      File.open(archive, 'ab') { |file| file.write('tampered') }
      output, status = prepare_command('resume', options, state, environment)

      refute status.success?
      assert_includes JSON.parse(output).fetch('blockers').join, 'retained output changed'
      assert_equal "signed\n", File.read(File.join(directory, 'sign-count'))
    end
  end

  def test_preview_and_prepare_block_an_unavailable_approved_private_key
    Dir.mktmpdir('undokit-preparation-test-') do |directory|
      options, environment = preparation_fixture(directory)
      bin = environment.fetch('PATH').split(':').first
      security = File.join(bin, 'security')
      File.write(security, "#!/bin/sh\nif [ \"$1\" = find-certificate ]; then cat \"$UNDOKIT_SYNTHETIC_FIXTURE/fixture.pem\"; fi\n")
      state = File.join(directory, 'preparation')

      output, status = prepare_command('preview', options, state, environment)
      refute status.success?
      assert_includes JSON.parse(output).fetch('blockers').join, 'no usable signing identity/private key'
      refute File.exist?(state)

      output, status = prepare_command('prepare', options, state, environment)
      refute status.success?
      assert_includes JSON.parse(output).fetch('blockers').join, 'no usable signing identity/private key'
      assert File.file?(File.join(state, 'state.json'))
      assert_empty Dir.glob(File.join(state, 'signing-*'))
    end
  end

  def test_two_branches_can_propose_build_six_until_an_earlier_patch_publishes_it
    Dir.mktmpdir('undokit-preparation-test-') do |directory|
      options, environment = preparation_fixture(directory, published: ['1.0.0', '5'], candidate: ['1.1.0', '6'])
      snapshot_path = environment.fetch('UNDOKIT_PREFLIGHT_FIXTURE')
      snapshot = JSON.parse(File.read(snapshot_path))
      initial_release = snapshot.fetch('inventory').fetch('published').first.fetch('sourceCommit')
      git(options, 'checkout', '-qb', 'maintenance/1.0', initial_release)
      File.write(File.join(options.fetch(:source), 'Project.xcconfig'), "MARKETING_VERSION = 1.0.1\nCURRENT_PROJECT_VERSION = 6\n")
      git_commit(options, 'Propose patch')
      patch = git(options, 'rev-parse', 'HEAD')
      git(options, 'update-ref', 'refs/remotes/origin/maintenance/1.0', patch)
      snapshot.fetch('branchTips')['maintenance/1.0'] = patch
      snapshot.fetch('milestone')['title'] = '1.0.1'
      snapshot.fetch('ci').merge!('headBranch' => 'maintenance/1.0', 'headSha' => patch)
      File.write(snapshot_path, JSON.generate(snapshot))

      patch_options = options.merge(branch: 'maintenance/1.0', commit: patch, version: '1.0.1',
                                    docs: File.join(directory, 'patch-docs'))
      FileUtils.cp_r(options.fetch(:docs), patch_options.fetch(:docs))
      match_documentation_identity(patch_options)
      state = File.join(directory, 'preparation')
      output, status = prepare_command('preview', patch_options, state, environment)
      assert status.success?, output

      git(options, 'checkout', '-q', 'main')
      snapshot.fetch('milestone')['title'] = '1.1.0'
      snapshot.fetch('ci').merge!('headBranch' => 'main', 'headSha' => options[:commit])
      File.write(snapshot_path, JSON.generate(snapshot))
      output, status = prepare_command('preview', options, state, environment)
      assert status.success?, output

      git(options, '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'tag', '-am', 'Published patch', '1.0.1', patch)
      snapshot.fetch('releases').first['isLatest'] = false
      snapshot.fetch('releases') << {'tagName' => '1.0.1', 'isDraft' => false, 'isPrerelease' => false, 'isLatest' => true}
      snapshot.fetch('inventory').fetch('published') << {
        'version' => '1.0.1', 'frameworkBuildNumber' => '6', 'sourceCommit' => patch, 'archiveSHA256' => 'b' * 64
      }
      File.write(snapshot_path, JSON.generate(snapshot))
      output, status = prepare_command('prepare', options, state, environment)

      refute status.success?
      assert_includes JSON.parse(output).fetch('blockers').join, 'build number must exceed published build 6'
      assert_empty Dir.glob(File.join(state, 'signing-*'))
    end
  end

  private

  def control_verification(environment)
    bin = environment.fetch('PATH').split(':').first
    codesign = File.join(bin, 'codesign')
    FileUtils.mkdir_p(File.join(bin, 'delegate'))
    File.rename(codesign, File.join(bin, 'delegate', 'codesign'))
    File.write(codesign, <<~'RUBY'.sub('#!/usr/bin/env ruby', '#!' + RbConfig.ruby))
      #!/usr/bin/env ruby
      root = ENV.fetch('UNDOKIT_SYNTHETIC_FIXTURE')
      if ARGV.include?('--sign')
        File.open(File.join(root, 'sign-count'), 'a') { |file| file.puts('signed') }
      elsif ARGV.include?('--verify')
        counter = File.join(root, 'verify-count')
        count = (File.file?(counter) ? Integer(File.read(counter)) : 0) + 1
        File.write(counter, count)
        abort 'synthetic late verification failure' if count == 3 && ENV['UNDOKIT_FAIL_FINAL_VERIFICATION'] == '1'
      end
      exec(File.join(__dir__, 'delegate', 'codesign'), *ARGV)
    RUBY
    File.chmod(0o755, codesign)
  end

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
        def snapshot(branch:, commit:, version:, source:)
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
      ci: {status: 'completed', conclusion: 'success', id: 1234, headSha: options[:commit],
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
    runner = [RbConfig.ruby, options.fetch(:command, COMMAND), command, '--state', state]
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
