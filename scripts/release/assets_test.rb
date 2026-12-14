# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'minitest/autorun'
require 'tmpdir'
require_relative 'qualification-fixture'

class ReleaseAssetsTest < Minitest::Test
  include QualificationFixture

  COMMAND = File.join(__dir__, 'assets.rb')
  ZIP = 'UndoKit-0.2.0-build9.xcframework.zip'
  DOCS = 'UndoKit-0.2.0-documentation.tar.gz'
  MANIFEST = 'UndoKit-0.2.0-manifest.json'
  QUALIFICATION = 'UndoKit-0.2.0-qualification.json'
  NAMES = [ZIP, DOCS, MANIFEST, QUALIFICATION, 'SHA256SUMS'].sort.freeze

  def setup
    @root = Dir.mktmpdir('undokit-assets-')
    @options = qualification_fixture(@root)
    @candidate = @options.fetch(:candidate)
    @package = File.join(@root, 'package')
    @assets = File.join(@package, 'assets')
    @inventory = File.join(@package, 'inventory.json')
    @qualification = File.join(@options.fetch(:output), 'qualification.json')
    out, error, status = qualify_command(@options)
    assert_equal 1, status.exitstatus, out + error
    # Only the outcome is simulated. Use the qualification CLI's actual candidate identity.
    report = qualification_report(@options)
    report['readyForApproval'] = true
    report['forwardPorts']['status'] = 'pass'
    report['checks'].each { |check| check['status'] = 'passed' if check['required'] }
    File.write(@qualification, JSON.pretty_generate(report))
    @qualification_sha = digest(@qualification)
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def digest(path)
    Digest::SHA256.file(path).hexdigest
  end

  def run_assets(*args)
    Open3.capture2e(@options.fetch(:environment), RbConfig.ruby, COMMAND, *args)
  end

  def freeze_assets
    run_assets('freeze', '--candidate', @candidate, '--manifest-sha256', @options.fetch(:manifest_sha256),
               '--qualification', @qualification, '--qualification-sha256', @qualification_sha, '--output', @package)
  end

  def test_freezes_only_the_five_original_assets_after_the_staging_transport_expires
    FileUtils.remove_entry(@options.fetch(:docs))
    text, status = freeze_assets
    assert status.success?, text
    assert_equal NAMES, Dir.children(@assets).sort
    inventory = JSON.parse(File.read(@inventory))
    assert_equal NAMES, inventory.fetch('assets').keys.sort
    NAMES.each do |name|
      assert_equal digest(File.join(@assets, name)), inventory.fetch('assets').fetch(name)
    end
    assert_includes text, digest(@inventory)
    assert_equal @options[:commit], inventory.fetch('sourceCommit')
    assert_equal @options[:manifest_sha256], inventory['assets'][MANIFEST]
    assert_equal @qualification_sha, inventory['assets'][QUALIFICATION]
    [ZIP, 'SHA256SUMS'].each do |name|
      assert_equal File.binread(File.join(@candidate, name)), File.binread(File.join(@assets, name))
    end
  end

  def test_even_a_pinned_qualification_must_describe_this_ready_candidate
    [
      ['sourceCommit', 'b' * 40],
      ['archiveSHA256', 'f' * 64],
      ['manifestSHA256', '1' * 64],
      ['candidateID', 'e' * 64],
      ['toolchain', {'xcodeVersion' => 'other'}],
      ['documentation', {}]
    ].each do |key, value|
      reject_report { |report| report.fetch('candidate')[key] = value }
    end
    reject_report { |report| report['mode'] = 'simulated' }
    reject_report { |report| report['readyForApproval'] = false }
    reject_report { |report| report['forwardPorts']['status'] = 'blocked' }
    reject_report { |report| report['checks'].first['status'] = 'failed' }
  end

  def test_refuses_changed_retained_inputs_before_leaving_a_package
    [
      @qualification,
      File.join(@candidate, 'manifest.json'),
      File.join(@candidate, ZIP),
      File.join(@candidate, 'SHA256SUMS'),
      File.join(@candidate, 'inputs/documentation/site/index.html'),
      File.join(@candidate, 'inputs/documentation/producer.json'),
      File.join(@candidate, 'inputs/documentation/archive/data')
    ].each do |path|
      original = File.binread(path)
      File.binwrite(path, original + ' ')
      text, status = freeze_assets
      refute status.success?, text
      refute File.exist?(@package)
      File.binwrite(path, original)
    end
    [ZIP, 'SHA256SUMS'].each do |name|
      path = File.join(@candidate, name)
      File.rename(path, path + '.copy')
      File.symlink(name + '.copy', path)
      text, status = freeze_assets
      refute status.success?, text
      refute File.exist?(@package)
      File.rename(path + '.copy', path)
    end
  end

  def reject_report
    original = File.binread(@qualification)
    report = JSON.parse(original)
    yield report
    File.write(@qualification, JSON.generate(report))
    @qualification_sha = digest(@qualification)
    text, status = freeze_assets
    refute status.success?, text
    assert_match(/qualification/i, text)
    refute File.exist?(@package)
    File.binwrite(@qualification, original)
  end

  def test_retains_the_qualification_reviewers_physical_waiver
    report = qualification_report(@options)
    physical = report.fetch('checks').find { |check| check['check'] == 'physical-behavior' }
    physical.merge!('required' => false, 'status' => 'waived', 'limitation' => 'Fixture limitation',
                    'authority' => 'https://github.com/Folio-Suite/UndoKit/issues/149#issuecomment-1')
    File.write(@qualification, JSON.generate(report))
    @qualification_sha = digest(@qualification)
    text, status = freeze_assets
    assert status.success?, text
    assert_equal report, JSON.parse(File.read(File.join(@assets, QUALIFICATION)))
  end

  def test_retries_use_the_same_frozen_files_even_without_the_candidate_or_staging_download
    text, status = freeze_assets
    assert status.success?, text
    inventory_sha = digest(@inventory)
    archive = File.join(@assets, DOCS)
    before = File.stat(archive)
    text, status = freeze_assets
    refute status.success?, text
    FileUtils.remove_entry(@candidate)
    FileUtils.remove_entry(@options.fetch(:docs))
    2.times do
      text, status = run_assets('verify', '--package', @package, '--inventory-sha256', inventory_sha)
      assert status.success?, text
      assert_includes text, inventory_sha
      assert_equal before.ino, File.stat(archive).ino
      assert_equal before.mtime, File.stat(archive).mtime
    end
  end

  def test_verification_refuses_missing_extra_substituted_or_relabelled_files
    text, status = freeze_assets
    assert status.success?, text
    inventory_sha = digest(@inventory)
    verify = lambda do
      output, result = run_assets('verify', '--package', @package, '--inventory-sha256', inventory_sha)
      refute result.success?, output
    end
    NAMES.each do |name|
      path = File.join(@assets, name)
      original = File.join(@root, name)
      File.rename(path, original)
      verify.call
      refute File.exist?(path)
      File.symlink(original, path)
      verify.call
      File.unlink(path)
      File.write(path, 'substitute')
      verify.call
      File.rename(original, path)
    end
    extra = File.join(@assets, '.extra')
    File.write(extra, 'unrelated evidence')
    verify.call
    File.unlink(extra)
    inventory = JSON.parse(File.read(@inventory))
    inventory['sourceCommit'] = '0' * 40
    File.write(@inventory, JSON.generate(inventory))
    verify.call
    text, status = run_assets('verify', '--package', @package, '--inventory-sha256', digest(@inventory))
    refute status.success?, text
    assert_match(/identity/, text)
  end

  def test_matching_file_hashes_cannot_pair_an_unrelated_site_with_the_original_manifest
    text, status = freeze_assets
    assert status.success?, text
    doc = File.join(@assets, DOCS)
    staged = @options.fetch(:docs)
    File.write(File.join(staged, 'site/index.html'), 'replacement export')
    assert system({'COPYFILE_DISABLE' => '1'}, 'tar', '-czf', doc, '-C', staged, 'archive', 'site', 'manifest.json', 'producer.json')
    inventory = JSON.parse(File.read(@inventory))
    inventory.fetch('assets')[DOCS] = digest(doc)
    File.write(@inventory, JSON.generate(inventory))
    text, status = run_assets('verify', '--package', @package, '--inventory-sha256', digest(@inventory))
    refute status.success?, text
    assert_match(/site checksum/, text)
  end
end
