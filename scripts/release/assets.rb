#!/usr/bin/env ruby
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require_relative 'candidate'
require_relative 'qualification-policy'
require_relative '../documentation/release-asset'

class ReleaseAssets
  IDENTITY = %w[schemaVersion candidateID sourceCommit releaseVersion frameworkBuildNumber].freeze
  FREEZE = %i[candidate manifest_sha256 qualification qualification_sha256 output].freeze
  VERIFY = %i[package inventory_sha256].freeze

  def self.run(argv)
    command = argv.shift
    options = {}
    parser = OptionParser.new do |flags|
      flags.banner = 'Usage: assets.rb freeze --candidate DIR --manifest-sha256 SHA --qualification FILE --qualification-sha256 SHA --output NEW_DIR'
      flags.separator '       assets.rb verify --package DIR --inventory-sha256 SHA'
      (FREEZE + VERIFY).each do |key|
        flags.on("--#{key.to_s.tr('_', '-')} VALUE") { |value| options[key] = value }
      end
    end
    if %w[-h --help].include?(command)
      puts parser
      return 0
    end
    parser.parse!(argv)
    case command
    when 'freeze'
      raise ArgumentError, parser.to_s unless argv.empty? && options.keys.sort == FREEZE.sort
      new(options.fetch(:output)).assemble(options)
    when 'verify'
      raise ArgumentError, parser.to_s unless argv.empty? && options.keys.sort == VERIFY.sort
      new(options.fetch(:package)).verify(options.fetch(:inventory_sha256))
    else
      raise ArgumentError, parser.to_s
    end
    0
  rescue StandardError => error
    warn "assets: #{error.message}"
    1
  end

  def initialize(path)
    expanded = File.expand_path(path)
    @root = File.join(File.realpath(File.dirname(expanded)), File.basename(expanded))
    @assets = File.join(@root, 'assets')
    @inventory = File.join(@root, 'inventory.json')
  end

  def assemble(options)
    candidate = File.realpath(options.fetch(:candidate))
    raise 'choose a new package directory' if File.exist?(@root) || File.symlink?(@root)
    raise 'package must be outside the candidate' if @root.start_with?(candidate + '/')

    manifest_path = File.join(candidate, 'manifest.json')
    qualification = options.fetch(:qualification)
    check_digest(manifest_path, options.fetch(:manifest_sha256))
    check_digest(qualification, options.fetch(:qualification_sha256))
    manifest = UndoKitCandidate.verify(candidate)
    check_qualification(UndoKitCandidate.json(qualification), manifest, options.fetch(:manifest_sha256))
    version = manifest.fetch('releaseVersion')
    build = manifest.fetch('frameworkBuildNumber')
    names = self.class.filenames(version, build)
    raise 'unexpected candidate ZIP name' unless manifest.fetch('archivePath') == names[:zip]

    Dir.mktmpdir('.undokit-assets-', File.dirname(@root)) do |work|
      assets = File.join(work, 'assets')
      Dir.mkdir(assets)
      checksum = "#{manifest.fetch('archiveSHA256')}  #{names[:zip]}\n"
      originals = {
        names[:zip] => [File.join(candidate, names[:zip]), manifest.fetch('archiveSHA256')],
        names[:checksums] => [File.join(candidate, names[:checksums]), Digest::SHA256.hexdigest(checksum)],
        names[:manifest] => [manifest_path, options.fetch(:manifest_sha256)],
        names[:qualification] => [qualification, options.fetch(:qualification_sha256)]
      }
      originals.each do |name, (source, sha)|
        regular_file!(source)
        destination = File.join(assets, name)
        FileUtils.copy_file(source, destination)
        check_digest(destination, sha)
      end
      UndoKitDocumentationReleaseAsset.package(
        artifact: File.join(candidate, 'inputs', 'documentation'),
        release_provenance: File.join(assets, names[:manifest]), output: File.join(assets, names[:docs])
      )
      inventory = manifest.slice(*IDENTITY)
      inventory['assets'] = names.values.sort.to_h { |name| [name, digest(File.join(assets, name))] }
      UndoKitCandidate.write_json(File.join(work, 'inventory.json'), inventory)
      Dir.mkdir(@root, 0o700)
      File.rename(assets, @assets)
      File.rename(File.join(work, 'inventory.json'), @inventory)
    end
    puts "Inventory SHA-256: #{digest(@inventory)}"
  end

  def verify(inventory_sha)
    verified_package(inventory_sha)
    puts "Verified five assets. Inventory SHA-256: #{inventory_sha}"
  end

  def verified_package(inventory_sha)
    check_digest(@inventory, inventory_sha)
    inventory = UndoKitCandidate.json(@inventory)
    names = self.class.filenames(inventory.fetch('releaseVersion'), inventory.fetch('frameworkBuildNumber'))
    hashes = inventory.fetch('assets')
    unless inventory['schemaVersion'] == 1 && hashes.keys.sort == names.values.sort &&
           !File.symlink?(@assets) && Dir.children(@assets).sort == names.values.sort
      raise 'expected exactly the five release assets and their hashes'
    end
    hashes.each { |name, sha| check_digest(File.join(@assets, name), sha) }
    manifest = UndoKitCandidate.json(File.join(@assets, names[:manifest]))
    unless inventory.slice(*IDENTITY) == manifest.slice(*IDENTITY) && manifest['archivePath'] == names[:zip] &&
           manifest['archiveSHA256'] == hashes.fetch(names[:zip]) &&
           File.binread(File.join(@assets, names[:checksums])) == "#{hashes.fetch(names[:zip])}  #{names[:zip]}\n"
      raise 'package identity differs from the candidate manifest or ZIP checksum'
    end
    qualification = UndoKitCandidate.json(File.join(@assets, names[:qualification]))
    check_qualification(qualification, manifest, hashes.fetch(names[:manifest]))
    UndoKitDocumentationReleaseAsset.verify_archive!(File.join(@assets, names[:docs]), File.join(@assets, names[:manifest]))
    [inventory, qualification, hashes.fetch(names[:manifest])]
  end

  private

  def check_qualification(report, manifest, manifest_sha)
    unless report.fetch('mode', 'live') == QualificationPolicy.evidence_mode
      raise 'qualification evidence mode differs from the release policy'
    end

    fields = %w[sourceCommit releaseVersion frameworkBuildNumber candidateID archiveSHA256 configuration]
    expected = manifest.slice(*fields)
    expected['manifestSHA256'] = manifest_sha
    expected['documentation'] = manifest.fetch('documentation').slice('archiveTreeSHA256', 'siteTreeSHA256', 'producerSHA256')
    toolchain = manifest.fetch('toolchain')
    expected['toolchain'] = QualificationPolicy.toolchain(toolchain.fetch('xcodebuildVersion').join("\n"),
                                                        toolchain.fetch('swiftVersion').join("\n"))
    candidate = report.fetch('candidate')
    unless report['schemaVersion'] == 1 && candidate.slice(*expected.keys) == expected && expected['configuration'] == 'Release'
      raise 'qualification does not match this candidate, original manifest and staged documentation'
    end
    unless report['readyForApproval'] == true && report.dig('forwardPorts', 'status') == 'pass' &&
           %w[standard recovery-patch].include?(report['profile'])
      raise 'qualification is not ready for review'
    end
    checks = report.fetch('checks')
    policy = QualificationPolicy.checks(report['profile'])
    by_name = checks.to_h { |check| [check.fetch('check'), check] }
    unless by_name.size == checks.size && by_name.keys.sort == policy.map { |check| check.fetch('check') }.sort
      raise 'qualification has missing, duplicate or unexpected checks'
    end
    policy.each do |rule|
      next unless rule['required']

      check = by_name.fetch(rule.fetch('check'))
      next if check['status'] == 'passed'
      # Qualification records the independently reviewed physical scope decision.
      next if check['check'] == 'physical-behavior' && check['status'] == 'waived' && check['required'] == false &&
              !check['authority'].to_s.empty? && !check['limitation'].to_s.empty?

      raise "qualification has an unresolved check: #{rule.fetch('check')}"
    end
  end

  def self.filenames(version, build)
    unless /\A\d+\.\d+\.\d+\z/.match?(version) && /\A[1-9]\d*\z/.match?(build)
      raise 'invalid release version or build'
    end
    prefix = "UndoKit-#{version}"
    {zip: "#{prefix}-build#{build}.xcframework.zip", checksums: 'SHA256SUMS',
     manifest: "#{prefix}-manifest.json", qualification: "#{prefix}-qualification.json",
     docs: "#{prefix}-documentation.tar.gz"}
  end

  def regular_file!(path)
    raise "expected regular file #{File.basename(path)}" unless File.file?(path) && !File.symlink?(path)
  end

  def digest(path)
    regular_file!(path)
    Digest::SHA256.file(path).hexdigest
  end

  def check_digest(path, expected)
    raise "SHA-256 mismatch for #{File.basename(path)}" unless digest(path) == expected
  end
end

exit ReleaseAssets.run(ARGV) if $PROGRAM_NAME == __FILE__
