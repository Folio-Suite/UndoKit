# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'digest'
require 'fileutils'
require 'json'
require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'shellwords'
require 'tmpdir'
require_relative 'fixture'
require_relative '../documentation/release-asset'

class PublicInstallTest < Minitest::Test
  include CandidateFixture
  CLI = File.expand_path('public-install.rb', __dir__)
  VERSION = '1.2.3'.freeze
  COMMAND = File.join(__dir__, 'candidate.rb')
  RELEASE = "https://github.com/Folio-Suite/UndoKit/releases/tag/#{VERSION}".freeze
  DOWNLOAD = "https://github.com/Folio-Suite/UndoKit/releases/download/#{VERSION}".freeze
  ZIP = "UndoKit-#{VERSION}-build4.xcframework.zip".freeze
  MANIFEST = "UndoKit-#{VERSION}-manifest.json".freeze
  QUALIFICATION = "UndoKit-#{VERSION}-qualification.json".freeze
  DOCS = "UndoKit-#{VERSION}-documentation.tar.gz".freeze

  def setup
    @root = Dir.mktmpdir('public-install-test-')
    @inventory = File.join(@root, 'inventory.json')
    File.write(@inventory, '{}')
    @bin = File.join(@root, 'bin')
    Dir.mkdir(@bin)
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_rejects_inventory_that_differs_from_the_retained_digest
    stdout, stderr, status = verify(digest: 'a' * 64)
    refute status.success?
    assert_empty stdout
    assert_equal "public-install: retained inventory SHA-256 mismatch\n", stderr
  end

  def test_rejects_changed_public_bytes_even_when_github_reports_the_retained_hash
    release_fixture
    File.write(File.join(@root, DOCS), 'changed documentation')
    stdout, stderr, status = verify
    refute status.success?
    assert_empty stdout
    assert_equal "public-install: SHA-256 mismatch for #{DOCS}\n", stderr
  end

  def test_malformed_public_metadata_does_not_expose_paths_or_payloads
    release_fixture
    release = JSON.parse(File.read(File.join(@root, 'release.json')))
    File.write(File.join(@root, 'release.json'), JSON.generate(release.merge('assets' => nil)))
    stdout, stderr, status = verify
    refute status.success?
    assert_empty stdout
    assert_equal "public-install: invalid arguments, unreadable input or malformed evidence\n", stderr
  end

  def test_rejects_a_public_tag_signed_by_an_untrusted_key
    head = tag_fixture
    release_fixture(source_commit: head)
    File.write(File.join(@root, 'signers'), "fixture #{File.read(File.join(@root, 'stranger.pub'))}")
    stdout, stderr, status = verify
    refute status.success?
    assert_empty stdout
    assert_equal "public-install: trusted release tag signature verification failed\n", stderr
  end

  def test_rejects_an_unsigned_xcframework_without_exposing_signing_tool_output
    head = tag_fixture
    release_fixture(source_commit: head, archive: true)
    trust_signer
    executable('codesign', <<~RUBY)
      warn 'private diagnostic output'
      exit 1
    RUBY
    stdout, stderr, status = verify
    refute status.success?
    assert_empty stdout
    assert_equal "public-install: strict XCFramework signature verification failed\n", stderr
  end

  def test_reports_a_release_only_after_both_clean_consumers_edit_and_reopen
    source_commit = published_candidate_fixture
    swift_fixture(source_commit)
    stdout, stderr, status = verify
    assert status.success?, stderr
    assert_empty stderr
    assert_equal({'schemaVersion' => 1, 'version' => VERSION, 'sourceCommit' => source_commit,
                  'releaseURL' => RELEASE, 'githubLatest' => '1.3.0', 'installation' => 'passed',
                  'tagObject' => @tag_object, 'assets' => JSON.parse(File.read(@inventory)).fetch('assets'),
                  'documentationSamples' => @expected_samples},
                 JSON.parse(stdout))
  end

  def test_rejects_a_simulated_qualification_even_with_matching_downloads
    swift_fixture(published_candidate_fixture(simulated: true))
    stdout, stderr, status = verify
    refute status.success?
    assert_empty stdout
    assert_match(/qualification/, stderr)
  end

  def published_candidate_fixture(simulated: false)
    root = File.join(@root, 'candidate-fixture')
    Dir.mkdir(root)
    inputs = fixture(root).merge(version: VERSION, build_number: '4')
    site = File.join(inputs.fetch(:docs), 'site')
    FileUtils.mkdir_p(File.join(site, 'data/documentation/undokit'))
    topics = %w[undokit undokit/installingundokit undokit/historysession].map { |name| "data/documentation/#{name}.json" }
    topics.each { |path| File.write(File.join(site, path), JSON.generate('topic' => path)) }
    artifacts(inputs)
    @expected_samples = (topics + %w[index/index.json index/navigator.index]).to_h do |path|
      [path, Digest::SHA256.file(File.join(site, path)).hexdigest]
    end
    @candidate_environment = boundary_tools(root)
    output, status = candidate_command(inputs, @candidate_environment)
    assert status.success?, output
    head = tag_fixture(repository: inputs.fetch(:source))
    candidate = inputs.fetch(:output)
    FileUtils.cp(File.join(candidate, ZIP), @root)
    FileUtils.cp(File.join(candidate, 'SHA256SUMS'), @root)
    FileUtils.cp(File.join(candidate, 'manifest.json'), File.join(@root, MANIFEST))
    UndoKitDocumentationReleaseAsset.package(artifact: inputs.fetch(:docs),
      release_provenance: File.join(@root, MANIFEST), output: File.join(@root, DOCS))
    manifest = JSON.parse(File.read(File.join(@root, MANIFEST)))
    identity = manifest.slice('schemaVersion', 'candidateID', 'releaseVersion', 'frameworkBuildNumber', 'sourceCommit')
    report = {'schemaVersion' => 1, 'candidate' => identity.merge('archiveSHA256' => manifest.fetch('archiveSHA256'),
              'manifestSHA256' => Digest::SHA256.file(File.join(@root, MANIFEST)).hexdigest)}
    report['mode'] = 'simulated' if simulated
    File.write(File.join(@root, QUALIFICATION), JSON.generate(report))
    release_fixture(identity: identity)
    trust_signer
    head
  end

  def swift_fixture(commit)
    executable('swift-fixture', <<~RUBY)
      require 'json'
      require 'fileutils'
      abort 'expected Swift' unless ARGV.shift == 'swift'
      root = ARGV.fetch(ARGV.index('--package-path') + 1)
      products = File.join(root, 'build', 'release')
      manifest = File.read(File.join(root, 'Package.swift'))
      if root.end_with?('/source')
        abort 'missing exact release dependency' unless manifest.include?('exact: "#{VERSION}"') &&
          manifest.include?('https://github.com/Folio-Suite/UndoKit.git') && !manifest.include?('.binaryTarget')
        if ARGV.include?('resolve')
          pin = {'identity' => 'undokit', 'kind' => 'remoteSourceControl',
                 'location' => 'https://github.com/Folio-Suite/UndoKit.git',
                 'state' => {'revision' => '#{commit}', 'version' => '#{VERSION}'}}
          File.write(File.join(root, 'Package.resolved'), JSON.generate('pins' => [pin]))
          exit
        end
        runtime = File.join(products, 'libUndoKit.dylib')
        FileUtils.mkdir_p(products)
        File.write(runtime, 'synthetic dynamic library')
      else
        abort 'binary route must not resolve source' unless manifest.include?('.binaryTarget') &&
          !manifest.include?('.package(') && !ARGV.include?('resolve')
        FileUtils.mkdir_p(products)
        FileUtils.cp_r(File.join(root, 'UndoKit.xcframework', 'macos', 'UndoKit.framework'), products)
        runtime = File.join(products, 'UndoKit.framework', 'UndoKit')
      end
      if ARGV.include?('--show-bin-path')
        puts products
        exit
      end
      File.write(File.join(products, 'InstallProbe'), <<~PROBE)
        \#!#{RbConfig.ruby} --disable-gems
        require 'json'
        require 'fileutils'
        history = ENV.fetch('UNDOkit_CONSUMER_ROOT')
        abort 'history must be clean and route-local' if File.exist?(history) || !history.start_with?(#{'#{root.inspect}'})
        FileUtils.mkdir_p(history)
        report = {'platform' => 'macOS', 'hostValue' => 'alpha-beta', 'groupMemberCount' => 2,
                  'receiptCount' => 3, 'appliedDeliveries' => 3, 'appliedMembers' => 6,
                  'reopenedCanUndo' => true, 'reopenedCanRedo' => false, 'bundledModelLoaded' => true}
        File.write(ENV.fetch('UNDOkit_CONSUMER_REPORT'), JSON.generate(report))
        warn "dyld[12]: <SYNTHETIC> #{'#{runtime}'}"
      PROBE
      File.chmod(0700, File.join(products, 'InstallProbe'))
    RUBY
    shim = File.join(@bin, 'xcrun')
    File.write(shim, <<~SH)
      #!/bin/sh
      if [ "$1" = --sdk ]; then
        exec /usr/bin/xcrun "$@"
      fi
      SDKROOT='' exec #{Shellwords.escape(File.join(@bin, 'swift-fixture'))} "$@"
    SH
    File.chmod(0o700, shim)
  end

  def trust_signer
    File.write(File.join(@root, 'signers'), "fixture #{File.read(File.join(@root, 'signer.pub'))}")
  end

  def tag_fixture(repository: nil)
    create_repository = repository.nil?
    repository ||= File.join(@root, 'repository')
    git = ['/usr/bin/git', '-C', repository, '-c', 'user.name=Release Test', '-c', 'user.email=release@test.invalid']
    if create_repository
      run!('/usr/bin/git', 'init', '-q', '--template=', repository)
      run!(*git, 'commit', '--allow-empty', '--no-gpg-sign', '-m', 'Synthetic release')
    end
    signer = File.join(@root, 'signer')
    [signer, File.join(@root, 'stranger')].each { |key| run!('ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', key) }
    run!(*git, '-c', 'gpg.format=ssh', '-c', "user.signingkey=#{signer}", 'tag', '-s', '-m', "UndoKit #{VERSION}", VERSION)
    executable('git', <<~RUBY)
      arguments = ARGV.map do |argument|
        argument == 'https://github.com/Folio-Suite/UndoKit.git' ? #{repository.inspect} : argument
      end
      exec '/usr/bin/git', *arguments
    RUBY
    @tag_object = run!(*git, 'rev-parse', "refs/tags/#{VERSION}").strip
    run!(*git, 'rev-parse', 'HEAD').strip
  end

  def run!(*command)
    output, status = Open3.capture2e(*command)
    assert status.success?, output
    output
  end

  def release_fixture(source_commit: 'c' * 40, archive: false, identity: nil)
    synthetic_bytes = identity.nil?
    identity ||= {'schemaVersion' => 1, 'releaseVersion' => VERSION, 'frameworkBuildNumber' => '4',
                'candidateID' => 'b' * 64, 'sourceCommit' => source_commit}
    [ZIP, MANIFEST, QUALIFICATION, DOCS, 'SHA256SUMS'].each do |name|
      File.write(File.join(@root, name), "Original #{name} bytes") if synthetic_bytes
    end
    if archive
      framework = File.join(@root, 'UndoKit.xcframework')
      Dir.mkdir(framework)
      File.write(File.join(framework, 'identity'), 'synthetic test bytes')
      File.delete(File.join(@root, ZIP))

      _, status = Open3.capture2e('zip', '-qr', ZIP, 'UndoKit.xcframework', chdir: @root)
      assert status.success?
      zip_sha = Digest::SHA256.file(File.join(@root, ZIP)).hexdigest
      File.write(File.join(@root, 'SHA256SUMS'), "#{zip_sha}  #{ZIP}\n")
      manifest = identity.merge('archivePath' => ZIP, 'archiveSHA256' => zip_sha,
                                'signedXCFrameworkTreeSHA256' => UndoKit::XCFrameworkAssembly.tree_sha256(framework),
                                'signing' => {'publisher' => 'Apple Distribution: Release Test',
                                              'teamIdentifier' => 'TESTTEAM00', 'certificateSHA256' => 'e' * 64})
      File.write(File.join(@root, MANIFEST), JSON.generate(manifest))
    end
    hashes = [ZIP, MANIFEST, QUALIFICATION, DOCS, 'SHA256SUMS'].to_h do |name|
      [name, Digest::SHA256.file(File.join(@root, name)).hexdigest]
    end
    assets = hashes.map do |name, hash|
      {'name' => name, 'digest' => "sha256:#{hash}", 'state' => 'uploaded',
       'browser_download_url' => "#{DOWNLOAD}/#{name}"}
    end
    release = {'tag_name' => VERSION, 'html_url' => RELEASE, 'draft' => false, 'prerelease' => false,
               'immutable' => true, 'id' => 42, 'assets' => assets}
    File.write(File.join(@root, 'release.json'), JSON.generate(release))
    latest = release.merge('tag_name' => '1.3.0', 'html_url' => 'https://github.com/Folio-Suite/UndoKit/releases/tag/1.3.0')
    File.write(File.join(@root, 'latest.json'), JSON.generate(latest))
    File.write(@inventory, JSON.generate(identity.merge('assets' => hashes)))
    executable('curl', <<~RUBY)
      require 'fileutils'
      root = #{ @root.inspect }
      url = ARGV.last
      if url == 'https://api.github.com/repos/Folio-Suite/UndoKit/releases/tags/#{VERSION}'
        print File.read(File.join(root, 'release.json'))
      elsif url == 'https://api.github.com/repos/Folio-Suite/UndoKit/releases/latest'
        print File.read(File.join(root, 'latest.json'))
      elsif url.start_with?('#{DOWNLOAD}/') && (target = ARGV.index('--output'))
        FileUtils.cp(File.join(root, File.basename(url)), ARGV.fetch(target + 1))
      else
        abort 'unexpected URL'
      end
    RUBY
  end

  def executable(name, script)
    path = File.join(@bin, name)
    File.write(path, "#!#{RbConfig.ruby} --disable-gems\n#{script}")
    File.chmod(0o700, path)
  end

  def verify(digest: Digest::SHA256.file(@inventory).hexdigest)
    environment = @candidate_environment || {}
    environment = environment.merge('PATH' => "#{@bin}:#{environment.fetch('PATH', ENV.fetch('PATH'))}")
    Open3.capture3(environment, RbConfig.ruby, CLI, '--inventory', @inventory, '--inventory-sha256', digest,
                   '--allowed-signers', File.join(@root, 'signers'))
  end
end
