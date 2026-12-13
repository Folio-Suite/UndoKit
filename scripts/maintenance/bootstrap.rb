# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'fileutils'
require 'open3'
require 'optparse'

module MaintenanceBootstrap
  TAG = 'refs/tags/1.0.0'.freeze
  TAG_OBJECT = '14bb12cbdafdafdddc2f6682aa9b417e93a99b52'.freeze
  RELEASE = 'e77cb0969bf62cac0e577af2b0f3a1b15a92c132'.freeze
  CI_REVIEW = '4c4e236b79193fa92f7ec53690b4ce0c71b9c16d'.freeze
  SETTINGS_REVIEW = 'f08da13bea86d056a4c35b924bb51b5025056bd6'.freeze

  # M01, M04–M08 before the M10/M11 changes to shared files.
  CI_PATHS = %w[
    .github/repository/release-lines.json
    docs/maintenance/api-baseline/README.md
    docs/maintenance/forward-ports.md
    docs/release-preparation.md
    docs/support.md
    docs/testing.md
    scripts/check-native-consumer.rb
    scripts/consumer/check-patch-test.rb
    scripts/consumer/check-patch.rb
    scripts/maintenance/check-fixtures.rb
    scripts/maintenance/check.rb
    scripts/maintenance/ci-changes-fixtures.rb
    scripts/maintenance/ci-changes.rb
    scripts/maintenance/ci-gate.rb
    scripts/maintenance/ci-gate_test.rb
    scripts/maintenance/ci-workflow_test.rb
    scripts/maintenance/forward-ports.rb
    scripts/maintenance/forward-ports_test.rb
    scripts/maintenance/release-lines.rb
    scripts/maintenance/release-lines_test.rb
    scripts/standard-simulator.rb
    scripts/test-native-ios-fixtures.rb
    scripts/test-native-ios-results.rb
    scripts/test-native-ios.rb
  ].freeze

  # M02 and M03, including the common milestone planner and both fixture suites.
  SETTINGS_PATHS = %w[
    .github/ISSUE_TEMPLATE/bug_report.md
    .github/ISSUE_TEMPLATE/feature_request.md
    .github/pull_request_template.md
    .github/repository/labels.json
    .github/repository/milestones.json
    .github/repository/settings.json
    .github/workflows/ci.yml
    CONTRIBUTING.md
    docs/agents/triage-labels.md
    docs/maintenance/repository-settings.md
    scripts/README.md
    scripts/maintenance/intake_test.rb
    scripts/maintenance/milestone-plan.rb
    scripts/repository/activation-evidence.rb
    scripts/repository/controls.rb
    scripts/repository/settings.rb
    scripts/repository/settings_test.rb
  ].freeze

  OMIT_LINES = {
    '.github/repository/release-lines.json' => [
      '      "pendingBranchCreation": true,'
    ],
    '.github/workflows/ci.yml' => [
      '          ruby scripts/release/forward-port-audit_test.rb',
      '          ruby scripts/release/preflight_test.rb',
      '          ruby scripts/release/prepare_test.rb'
    ],
    'scripts/README.md' => [
      '| [Candidate preparation](../docs/maintenance/candidate-preparation.md) | `release/preflight_test.rb`, `release/prepare_test.rb` |',
      '| [Candidate forward-port audit](../docs/maintenance/forward-port-audit.md) | `release/forward-port-audit_test.rb` |'
    ]
  }.freeze

  class Invalid < StandardError; end

  def self.git(*arguments)
    output, error, status = Open3.capture3('git', '--no-replace-objects', *arguments, binmode: true)
    return output if status.success?

    raise Invalid, "Git #{arguments.first} failed. Fetch the approved tag and reviewed source commits. #{error.strip}"
  end

  def self.verify_release
    tag = git('rev-parse', '--verify', TAG).strip
    commit = git('rev-parse', '--verify', "#{TAG}^{commit}").strip
    return if tag == TAG_OBJECT && commit == RELEASE

    raise Invalid, "#{TAG} must be the approved signed tag object #{TAG_OBJECT} at #{RELEASE}. Stop and inspect the tag."
  end

  def self.blob(revision, path)
    mode = git('ls-tree', '-z', revision, '--', path).split(' ', 2).first
    unless %w[100644 100755].include?(mode)
      raise Invalid, "Expected a regular Git file at #{revision}:#{path}."
    end

    [mode, git('cat-file', 'blob', "#{revision}:#{path}")]
  end

  def self.selected_files
    sources = CI_PATHS.to_h { |path| [path, CI_REVIEW] }.merge(SETTINGS_PATHS.to_h { |path| [path, SETTINGS_REVIEW] })
    sources.to_h do |path, revision|
      mode, contents = blob(revision, path)
      omitted = OMIT_LINES.fetch(path, []).map { |line| "#{line}\n" }
      omitted.each do |line|
        unless contents.lines.count(line) == 1
          raise Invalid, "Could not find the reviewed adjustment for #{path}."
        end
      end
      [path, [mode, (contents.lines - omitted).join]]
    end
  end

  def self.export(output)
    unless File.directory?(output) && !File.symlink?(output) && Dir.empty?(output)
      raise Invalid, 'Supply an existing empty output directory.'
    end

    verify_release
    files = selected_files
    files.each do |path, (mode, contents)|
      destination = File.join(output, path)
      FileUtils.mkdir_p(File.dirname(destination))
      File.open(destination, File::WRONLY | File::CREAT | File::EXCL | File::BINARY, 0o600) do |file|
        file.write(contents)
        file.chmod(mode == '100755' ? 0o755 : 0o644)
      end
    end
    puts "Exported #{files.length} reviewed bootstrap files."
  end

  def self.check(head)
    unless /\A[0-9a-f]{40}\z/.match?(head) && git('rev-parse', '--verify', "#{head}^{commit}").strip == head
      raise Invalid, 'Supply a full bootstrap commit ID.'
    end

    verify_release
    history = git('rev-list', '--parents', "#{RELEASE}..#{head}").lines.map(&:split)
    commits = history.map(&:first)
    parents = history.flat_map { |commit| commit.drop(1) }.uniq
    unless (parents - commits) == [RELEASE] && history.none? { |commit| commit.length == 1 }
      raise Invalid, "Bootstrap history must start at #{RELEASE}. Stop and inspect the branch ancestry."
    end

    files = selected_files
    commits.each do |commit|
      changed = git('diff-tree', '-m', '-r', '--no-commit-id', '--name-only', '--no-renames', '-z', commit).split("\0")
      unexpected = changed.uniq - files.keys
      unless unexpected.empty?
        raise Invalid, "Unexpected bootstrap paths in #{commit}: #{unexpected.sort.join(', ')}."
      end
    end

    changed = git('diff', '--name-only', '--no-renames', '-z', RELEASE, head, '--').split("\0")
    missing = files.keys - changed
    raise Invalid, "Missing bootstrap paths: #{missing.sort.join(', ')}." unless missing.empty?

    mismatched = files.keys.reject { |path| blob(head, path) == files.fetch(path) }
    unless mismatched.empty?
      raise Invalid, "Bootstrap contents or modes differ from review: #{mismatched.sort.join(', ')}."
    end

    puts "Verified #{files.length} reviewed bootstrap paths from #{RELEASE} through #{head}."
  end

  def self.run(arguments)
    command = arguments.shift
    output = head = nil
    parser = OptionParser.new do |options|
      options.banner = 'Usage: ruby scripts/maintenance/bootstrap.rb export --output EMPTY_DIR'
      options.separator '       ruby scripts/maintenance/bootstrap.rb check --head COMMIT'
      options.on('--output PATH') { |path| output = path }
      options.on('--head COMMIT') { |value| head = value }
    end
    parser.parse!(arguments)
    raise Invalid, parser.to_s unless arguments.empty?

    if command == 'export' && output && !head
      export(output)
    elsif command == 'check' && head && !output
      check(head)
    else
      raise Invalid, parser.to_s
    end
    0
  rescue Invalid, OptionParser::ParseError, SystemCallError => error
    warn "Maintenance bootstrap: #{error.message}"
    1
  end
end

exit MaintenanceBootstrap.run(ARGV) if $PROGRAM_NAME == __FILE__
