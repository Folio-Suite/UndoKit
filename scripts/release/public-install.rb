#!/usr/bin/env ruby
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'digest'
require 'json'
require 'open3'
require 'optparse'
require 'tmpdir'
require_relative 'assets'
require_relative 'public-install-consumer'

class PublicInstall
  class Invalid < StandardError; end

  OPTIONS = %w[inventory inventory-sha256 allowed-signers].freeze
  GITHUB = 'https://github.com/Folio-Suite/UndoKit'.freeze
  API = 'https://api.github.com/repos/Folio-Suite/UndoKit/releases'.freeze
  VERSION = /\A(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\z/.freeze
  COMMIT = /\A[0-9a-f]{40}\z/.freeze
  SHA256 = /\A[0-9a-f]{64}\z/.freeze

  def self.run(argv)
    options = {}
    parser = OptionParser.new do |flags|
      flags.banner = 'Usage: public-install.rb --inventory FILE --inventory-sha256 SHA --allowed-signers FILE'
      OPTIONS.each { |key| flags.on("--#{key} VALUE") { |value| options[key] = value } }
      flags.on('-h', '--help') { puts flags; return 0 }
    end
    parser.parse!(argv)
    raise Invalid, 'supply the retained inventory, digest and trusted SSH signers' unless argv.empty? && options.keys.sort == OPTIONS.sort

    new(options).verify
    0
  rescue Invalid, PublicInstallConsumer::Invalid => error
    warn "public-install: #{error.message}"
    1
  rescue StandardError
    # Evidence and tool failures can contain private paths and raw downloaded data.
    warn 'public-install: invalid arguments, unreadable input or malformed evidence'
    1
  end

  def initialize(options)
    @options = options
    @allowed_signers = File.expand_path(options.fetch('allowed-signers'))
  end

  def verify
    inventory = File.binread(@options.fetch('inventory'))
    expected = @options.fetch('inventory-sha256')
    unless SHA256.match?(expected) && Digest::SHA256.hexdigest(inventory) == expected
      raise Invalid, 'retained inventory SHA-256 mismatch'
    end
    @inventory = JSON.parse(inventory)
    validate_inventory!

    receipt = Dir.mktmpdir('undokit-public-install-') do |work|
      @work = File.realpath(work)
      @release_url = "#{GITHUB}/releases/tag/#{@version}"
      @release = release("tags/#{@version}", @version)
      unless @release['immutable'] == true || @version == '1.0.0'
        raise Invalid, 'GitHub release is not immutable'
      end
      download_assets!
      verify_tag!
      manifest = release_manifest!
      bundle = unpack_and_verify_signature!(manifest)
      samples = verify_supporting_assets!(manifest)
      PublicInstallConsumer.new(@work, 'source', git_environment).source!("#{GITHUB}.git", @version, @source_commit)
      runtime_sha = manifest.fetch('variants').fetch('macos').fetch('frameworkBinarySHA256')
      PublicInstallConsumer.new(@work, 'binary', git_environment).binary!(bundle, runtime_sha)
      unless release_identity(@release) == release_identity(release("tags/#{@version}", @version))
        raise Invalid, 'GitHub release metadata changed during verification'
      end

      confirm_tag!
      {'schemaVersion' => 1, 'version' => @version, 'sourceCommit' => @source_commit,
       'assets' => @hashes, 'releaseURL' => @release_url, 'githubLatest' => release('latest').fetch('tag_name'),
       'installation' => 'passed', 'tagObject' => @tag_object, 'documentationSamples' => samples}
    end
    puts JSON.generate(receipt)
  end

  private

  def validate_inventory!
    @version = @inventory.fetch('releaseVersion')
    @build = @inventory.fetch('frameworkBuildNumber')
    @source_commit = @inventory.fetch('sourceCommit')
    @hashes = @inventory.fetch('assets')
    unless @inventory['schemaVersion'] == 1 && VERSION.match?(@version) && /\A[1-9]\d*\z/.match?(@build) &&
           COMMIT.match?(@source_commit) && SHA256.match?(@inventory.fetch('candidateID')) && @hashes.is_a?(Hash)
      raise Invalid, 'invalid frozen release inventory'
    end

    names = ReleaseAssets.filenames(@version, @build)
    @zip, @manifest, @qualification, @docs = names.values_at(:zip, :manifest, :qualification, :docs)
    unless @hashes.keys.sort == names.values.sort &&
           @hashes.values.all? { |hash| SHA256.match?(hash) }
      raise Invalid, 'retained inventory must identify exactly the five release assets'
    end
  end

  def release(endpoint, expected_version = nil)
    data = JSON.parse(download("#{API}/#{endpoint}", 'GitHub release metadata'))
    version = data.fetch('tag_name')
    unless VERSION.match?(version) && (!expected_version || version == expected_version) &&
           data['html_url'] == "#{GITHUB}/releases/tag/#{version}" && data['draft'] == false && data['prerelease'] == false
      raise Invalid, 'GitHub metadata does not identify a stable public UndoKit release'
    end
    data
  end

  def release_identity(data)
    assets = data.fetch('assets').map do |entry|
      entry.slice('id', 'name', 'state', 'digest', 'browser_download_url')
    end.sort_by { |entry| entry.fetch('name') }
    data.slice('id', 'tag_name', 'html_url', 'draft', 'prerelease', 'immutable').merge('assets' => assets)
  end

  def download_assets!
    assets = @release.fetch('assets')
    unless assets.map { |entry| entry.fetch('name') }.sort == @hashes.keys.sort
      raise Invalid, 'GitHub release must contain exactly the five retained assets'
    end
    assets.each do |asset|
      name = asset.fetch('name')
      hash = @hashes.fetch(name)
      url = "#{GITHUB}/releases/download/#{@version}/#{name}"
      unless asset['browser_download_url'] == url && asset['state'] == 'uploaded' && asset['digest'] == "sha256:#{hash}"
        raise Invalid, "GitHub asset metadata differs for #{name}"
      end

      path = File.join(@work, name)
      download(url, "download of #{name}", '--output', path)
      raise Invalid, "SHA-256 mismatch for #{name}" unless Digest::SHA256.file(path).hexdigest == hash
    end
  end

  def verify_tag!
    repository = File.join(@work, 'tag.git')
    signers = File.join(@work, 'allowed-signers')
    File.binwrite(signers, File.binread(@allowed_signers))
    git_env = git_environment
    command!('temporary tag repository setup', 'git', 'init', '--bare', '--quiet', '--template=', repository, env: git_env)
    git = ['git', '-C', repository, '-c', "gpg.ssh.allowedSignersFile=#{signers}",
           '-c', 'gpg.minTrustLevel=fully', '-c', 'gpg.openpgp.program=false', '-c', 'gpg.x509.program=false']
    ref = "refs/tags/#{@version}"
    command!('public tag fetch', *git, 'fetch', '--no-tags', '--depth=1', "#{GITHUB}.git", "#{ref}:#{ref}", env: git_env)
    oid = command!('tag object read', *git, 'rev-parse', '--verify', ref, env: git_env).strip
    tag = command!('annotated tag object read', *git, 'cat-file', 'tag', oid, env: git_env)
    unless COMMIT.match?(oid) && tag.lines.first(3).map(&:chomp) == ["object #{@source_commit}", 'type commit', "tag #{@version}"]
      raise Invalid, 'public tag differs from the retained source commit or version'
    end

    unless tag.include?("\n-----BEGIN SSH SIGNATURE-----\n")
      raise Invalid, 'public tag has no trusted SSH release signature'
    end

    command!('trusted release tag signature verification', *git, 'verify-tag', oid, env: git_env)
    @tag_object = oid
  end

  def confirm_tag!
    ref = "refs/tags/#{@version}"
    public_tag = command!('public tag readback', 'git', 'ls-remote', '--exit-code', '--refs', "#{GITHUB}.git", ref,
                          env: git_environment).strip
    raise Invalid, 'public tag changed during verification' unless public_tag == "#{@tag_object}\t#{ref}"
  end

  def git_environment
    ENV.keys.grep(/\AGIT_/).to_h { |key| [key, nil] }.merge(
      'GIT_CONFIG_NOSYSTEM' => '1', 'GIT_CONFIG_GLOBAL' => File::NULL,
      'GIT_TERMINAL_PROMPT' => '0', 'GIT_NO_REPLACE_OBJECTS' => '1'
    )
  end

  def release_manifest!
    manifest = UndoKitCandidate.json(File.join(@work, @manifest))
    expected_sha = @hashes.fetch(@zip)
    unless ReleaseAssets::IDENTITY.all? { |field| manifest[field] == @inventory.fetch(field) } &&
           manifest['archivePath'] == @zip && manifest['archiveSHA256'] == expected_sha &&
           File.binread(File.join(@work, 'SHA256SUMS')) == "#{expected_sha}  #{@zip}\n"
      raise Invalid, 'downloaded manifest or SHA256SUMS differs from the retained release'
    end

    manifest
  end

  def unpack_and_verify_signature!(manifest)
    archive = File.join(@work, @zip)
    # Preserve distribution symlinks and macOS packaging metadata.
    directory = File.join(@work, 'unpacked')
    command!('XCFramework archive extraction', 'ditto', '-x', '-k', archive, directory)
    bundle = File.join(directory, 'UndoKit.xcframework')
    unless Dir.children(directory) == ['UndoKit.xcframework'] && File.directory?(bundle) && !File.symlink?(bundle) &&
           signed_tree(bundle) == manifest.fetch('signedXCFrameworkTreeSHA256')
      raise Invalid, 'XCFramework archive tree differs from the retained manifest'
    end

    signing = manifest.fetch('signing')
    unless /\AApple Distribution: .+\z/.match?(signing.fetch('publisher')) &&
           /\A[A-Z0-9]{10}\z/.match?(signing.fetch('teamIdentifier')) && SHA256.match?(signing.fetch('certificateSHA256'))
      raise Invalid, 'invalid retained Apple Distribution signing identity'
    end
    begin
      UndoKitCandidate.signature!(bundle, signing, File.join(@work, 'certificates'))
    rescue StandardError
      raise Invalid, 'strict XCFramework signature verification failed'
    end
    bundle
  end

  def signed_tree(bundle)
    UndoKitCandidate.safe_tree!(bundle)
  rescue ArgumentError, SystemCallError
    raise Invalid, 'XCFramework archive contains an unsafe tree'
  end

  def verify_supporting_assets!(manifest)
    qualification = UndoKitCandidate.json(File.join(@work, @qualification))
    # 1.0.0 recorded its candidate identity at the top level before freeze tooling existed.
    record = @version == '1.0.0' && !qualification.key?('candidate') ? qualification : qualification.fetch('candidate')
    fields = %w[candidateID releaseVersion frameworkBuildNumber sourceCommit archiveSHA256]
    unless qualification['schemaVersion'] == 1 && qualification.fetch('mode', 'live') == 'live' &&
           record.slice(*fields) == manifest.slice(*fields) &&
           record['manifestSHA256'] == @hashes.fetch(@manifest)
      raise Invalid, 'downloaded qualification record does not identify the retained release'
    end

    begin
      UndoKitDocumentationReleaseAsset.verify_archive!(File.join(@work, @docs), File.join(@work, @manifest)) do |site|
        UndoKitDocumentationReleaseAsset::SITE_SAMPLES.to_h do |path|
          [path, Digest::SHA256.file(File.join(site, path)).hexdigest]
        end
      end
    rescue StandardError
      raise Invalid, 'downloaded documentation does not match the retained manifest'
    end
  end

  def download(url, label, *options)
    command!(label, 'curl', '--disable', '--silent', '--show-error', '--fail', '--location',
             '--proto', '=https', '--proto-redir', '=https', '--max-redirs', '5',
             '--connect-timeout', '20', '--max-time', '300', *options, url)
  end

  def command!(label, *command, env: {})
    output, _, status = Open3.capture3(env, *command, chdir: @work, binmode: true)
    raise Invalid, "#{label} failed" unless status.success?

    output
  end
end

exit PublicInstall.run(ARGV) if $PROGRAM_NAME == __FILE__
