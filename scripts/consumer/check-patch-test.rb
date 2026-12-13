# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require "fileutils"
require "json"
require "minitest/autorun"
require "open3"
require "rbconfig"
require "tmpdir"

class PatchConsumerTest < Minitest::Test
  METHOD = "HistorySession.undo()\tswift.method\tpublic\tfunc undo() async\n".freeze
  RELATION = "HistoryResult\tconformsTo\tSwift.Sendable\n".freeze

  def setup
    @directory = Dir.mktmpdir("patch-consumer")
    @repo = File.join(@directory, "candidate")
    @baseline = File.join(@repo, "docs/maintenance/api-baseline")
    @lines = File.join(@directory, "release-lines.json")
    @runner = write_trusted_runner
    FileUtils.mkdir_p(@baseline)
    git("init", "-q")
    git("config", "user.name", "Fixture")
    git("config", "user.email", "fixture@example.invalid")
    git("config", "commit.gpgsign", "false")
    git("config", "tag.gpgsign", "false")
    %w[macos ios-simulator].each { |platform| write(platform, METHOD + RELATION) }
    write("package-debug", "testFailure()\tswift.func\tpublic\tfunc testFailure()\n")
    File.write(File.join(@repo, "Undo.swift"), "public func undo() async {}")
    git("add", ".")
    git("commit", "-qm", "Release")
    git("tag", "-a", "1.0.0", "-m", "Release")
    @supported = {"line" => "1.0", "branch" => "maintenance/1.0", "publishedVersion" => "1.0.0",
                  "state" => "supported", "startCommit" => git("rev-parse", "HEAD"),
                  "publishedBuild" => "5", "targetVersion" => "1.0.1"}
    @development = {"line" => "1.1", "branch" => "main", "state" => "development", "targetVersion" => "1.1.0"}
    registry(@supported, @development)
  end

  def registry(*entries)
    File.write(@lines, JSON.generate("schemaVersion" => 1, "lines" => entries))
  end

  def teardown
    FileUtils.remove_entry(@directory)
  end

  def test_rejects_signature_and_inventory_changed_together
    File.write(File.join(@repo, "Undo.swift"), "public func undo() {}")
    write("macos", METHOD.sub(" async", "") + RELATION)
    output, status = check
    refute status.success?
    assert_includes output, "macos.tsv"
    assert_includes output, "-#{METHOD}"
    assert_includes output, "+#{METHOD.sub(" async", "")}"
  end

  def write_trusted_runner
    trusted = File.join(@directory, "trusted", "scripts")
    FileUtils.mkdir_p(File.join(trusted, "consumer"))
    FileUtils.mkdir_p(File.join(trusted, "maintenance"))
    FileUtils.cp(File.join(__dir__, "../maintenance/release-lines.rb"), File.join(trusted, "maintenance"))
    %w[check-patch.rb public-api-inventory.rb].each do |file|
      FileUtils.cp(File.join(__dir__, file), File.join(trusted, "consumer"))
    end
    FileUtils.mkdir_p(File.join(@repo, "scripts"))
    File.write(File.join(@repo, "scripts/check-native-consumer.rb"), 'abort "used candidate runner"')
    File.write(File.join(trusted, "check-native-consumer.rb"), <<~'RUNNER')
      args = ARGV.each_slice(2).to_h
      root = args.fetch("--source-root")
      unless args.key?("--api-baseline")
        puts "minor review"
        exit 0
      end
      baseline = args.fetch("--api-baseline")
      abort "Candidate baseline" if baseline.start_with?(root)
      puts [args.fetch("--configuration"), args.fetch("--route"), args.fetch("--platform")].join(" ")
      puts File.read(File.join(baseline, "ios-simulator.tsv"))
      puts File.read(File.join(baseline, "package-debug.tsv"))
      puts File.read(File.join(root, "Undo.swift"))
    RUNNER
    File.join(trusted, "consumer/check-patch.rb")
  end

  def test_unchanged_patch_runs_trusted_consumer_against_the_tag
    %w[Debug Release].each do |config|
      output, status = check(config: config)
      assert status.success?, output
      assert_includes output, "#{config} both both"
      assert_includes output, METHOD + RELATION
      assert_includes output, "testFailure()"
      assert_includes output, "public func undo() async {}"
    end
  end

  def test_qualifying_minor_uses_its_own_review
    cut = @development.merge("branch" => "maintenance/1.1", "state" => "qualifying",
                             "startCommit" => @supported.fetch("startCommit"))
    registry(@supported, cut, @development.merge("line" => "1.2", "targetVersion" => "1.2.0"))
    output, status = check(branch: "maintenance/1.1")
    assert status.success?, output
    assert_includes output, "minor review"
  end

  def test_rejects_a_lightweight_tag_even_when_the_interfaces_match
    git("tag", "-d", "1.0.0")
    git("tag", "1.0.0")
    output, status = check
    refute status.success?
    assert_includes output, "annotated tag 1.0.0"
  end

  def test_rejects_added_and_removed_declarations_and_changed_relationships
    [
      [METHOD + RELATION + "HistorySession.new()\tswift.method\tpublic\tfunc new()\n", "+HistorySession.new()"],
      [RELATION, "-HistorySession.undo()"],
      [METHOD + RELATION.sub("Sendable", "Hashable"), "+HistoryResult\tconformsTo\tSwift.Hashable"]
    ].each do |inventory, diff|
      write("ios-simulator", inventory)
      output, status = check
      refute status.success?
      assert_includes output, "ios-simulator.tsv"
      assert_includes output, diff
    end
  end

  def test_rejects_a_changed_debug_exception
    write("package-debug", "otherFailure()\tswift.func\tpublic\tfunc otherFailure()\n")
    output, status = check
    refute status.success?
    assert_includes output, "package-debug.tsv"
    assert_includes output, "-testFailure()"
  end

  def test_unknown_line_or_wrong_release_cannot_select_a_minor_review
    output, status = check(branch: "maintenance/2.0")
    refute status.success?
    assert_includes output, "one reviewed release line"
    registry(@supported.merge("publishedVersion" => "1.1.0"), @development)
    output, status = check
    refute status.success?
    assert_includes output, "publishedVersion"
    registry(@supported, @development, @development)
    output, status = check
    refute status.success?
    assert_includes output, "Duplicate line"
  end

  private

  def write(name, inventory)
    File.write(File.join(@baseline, "#{name}.tsv"), inventory)
  end

  def git(*arguments)
    output, status = Open3.capture2e("git", "-C", @repo, *arguments)
    raise output unless status.success?
    output.strip
  end

  def check(config: "Debug", branch: "maintenance/1.0")
    Open3.capture2e(RbConfig.ruby, @runner, "--root", @repo,
                    "--branch", branch, "--lines", @lines, "--configuration", config)
  end
end
