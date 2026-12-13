# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'fileutils'
require 'json'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'

class ForwardPortsTest < Minitest::Test
  CLI = File.join(__dir__, 'forward-ports.rb')
  PATH = '.github/maintenance/1.0/127.json'

  def setup
    @root = Dir.mktmpdir
    git('init', '-q')
    git('config', 'user.name', 'Fixture')
    git('config', 'user.email', 'fixture@example.invalid')
    git('config', 'commit.gpgsign', 'false')
    write('UndoKit/History.swift', 'before')
    @base = commit
    @lines = { 'schemaVersion' => 1, 'lines' => [
      { 'line' => '1.0', 'branch' => 'maintenance/1.0', 'state' => 'supported',
        'startCommit' => @base, 'publishedVersion' => '1.0.0', 'publishedBuild' => '5', 'targetVersion' => '1.0.1' },
      { 'line' => '1.1', 'branch' => 'main', 'state' => 'development', 'targetVersion' => '1.1.0' }
    ] }
    @record = { 'issue' => 127, 'line' => '1.0', 'forward_ports' => [
      { 'required_by' => '1.1.0', 'issue' => 130, 'regression' => 'Refuse edits after Discard' }
    ] }
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_tooling_needs_no_production_issue
    write('scripts/maintenance/check.rb', '# setup')
    check(0, /No production change/)
  end

  def test_mixed_change_and_rename_out_of_sources_require_a_record
    write('scripts/maintenance/check.rb', '# setup')
    git('mv', 'UndoKit/History.swift', 'README.md')
    check(1, /Add a production record/)
  end

  def test_existing_issue_tracks_the_regression
    issues
    write('UndoKit/History.swift', 'fix')
    write(PATH, JSON.generate(@record))
    check(0, /127.*1\.1\.0.*130/)
  end

  def issues(failure = '')
    write('gh', <<~SH)
      #!/bin/sh
      [ "$1" = api ] || exit 1
      case "$2" in
        repos/Folio-Suite/UndoKit/issues/127|repos/Folio-Suite/UndoKit/issues/130|repos/Folio-Suite/UndoKit/issues/131) ;;
        *) exit 1 ;;
      esac
      n=${2##*/}
      if [ "$n" = 130 ]; then
        #{failure.empty? ? ':' : failure}
      fi
      echo "{\\"number\\":$n,\\"repository_url\\":\\"https://api.github.com/repos/Folio-Suite/UndoKit\\"}"
    SH
    File.chmod(0o755, File.join(@root, 'gh'))
  end

  def test_wrong_repository_and_pull_requests_are_not_issues
    write(PATH, JSON.generate(@record))
    issues(%q{echo '{"number":130,"repository_url":"https://api.github.com/repos/Other/UndoKit"}'; exit 0})
    check(1, /UndoKit issue/)
    issues(%q{echo '{"number":130,"repository_url":"https://api.github.com/repos/Folio-Suite/UndoKit","pull_request":{}}'; exit 0})
    check(1, /UndoKit issue/)
    issues('exit 1')
    check(2, /Incomplete.*130/)
  end

  def test_qualification_and_development_have_separate_deadlines
    issues
    @lines['lines'][1].merge!('state' => 'qualifying', 'branch' => 'maintenance/1.1', 'startCommit' => @base)
    @lines['lines'] << { 'line' => '1.2', 'branch' => 'main', 'state' => 'development', 'targetVersion' => '1.2.0' }
    write(PATH, JSON.generate(@record))
    check(1, /1\.2\.0/)
    check(0, /1\.1\.0.*130/, '--candidate')
    newer = @record['forward_ports'].first.merge('required_by' => '1.2.0')
    @record['forward_ports'] << newer
    write(PATH, JSON.generate(@record))
    check(1, /distinct/)
    newer['issue'] = 131
    write(PATH, JSON.generate(@record))
    check(0, /1\.1\.0.*130.*1\.2\.0.*131/)
  end

  def test_records_are_append_only_and_keyed_by_source
    issues
    write('.github/maintenance/1.0/130.json', JSON.generate(@record))
    check(1, /key/)
    git('mv', '.github/maintenance/1.0/130.json', PATH)
    @base = commit
    write(PATH, JSON.generate(@record.merge('issue' => 131)))
    check(1, /Preserve/)
    git('rm', '-q', PATH)
    check(1, /Preserve/)
  end

  def test_requires_valid_content_without_unreviewed_exemptions
    issues
    write(PATH, '{')
    check(1, /Invalid/)
    write(PATH, JSON.generate(@record.merge('exempt' => true)))
    check(1, /fields/)
    @record['forward_ports'].first['regression'] = ' '
    write(PATH, JSON.generate(@record))
    check(1, /regression/)
    @record['forward_ports'] = [{ 'required_by' => '1.1.0', 'unaffected' => 'Different code' }]
    write(PATH, JSON.generate(@record))
    check(1, /evidence/)
    @record['forward_ports'].first['evidence'] = 'Run 1234'
    write(PATH, JSON.generate(@record))
    check(0, /unaffected/)
  end

  def test_private_records_use_only_opaque_references
    issues('exit 1')
    private_path = '.github/maintenance/1.0/SEC-0123456789abcdef.json'
    @record['issue'] = 'SEC-0123456789abcdef'
    port = @record['forward_ports'].first
    port['issue'] = 'SEC-fedcba9876543210'
    port['regression'] = 'SEC-0000000000000001'
    write(private_path, JSON.generate(@record))
    check(0, /private/)
    port['regression'] = 'sensitive'
    write(private_path, JSON.generate(@record))
    check(1, /opaque/)
  end

  def test_only_exact_approved_backports_target_inactive_lines
    older = @lines['lines'].first
    older['state'] = 'inactive'
    older.delete('targetVersion')
    @lines['lines'][1].merge!('state' => 'supported', 'branch' => 'maintenance/1.1', 'startCommit' => @base,
                              'publishedVersion' => '1.1.0', 'publishedBuild' => '6', 'targetVersion' => '1.1.1')
    @lines['lines'] << { 'line' => '1.2', 'branch' => 'main', 'state' => 'development', 'targetVersion' => '1.2.0' }
    write('docs/README.md', '# release')
    check(1, /approval/)
    older.merge!('targetVersion' => '1.0.2', 'exceptionalBackportApproval' => 'Review 22')
    check(0, /1\.0\.2/)
  end

  def test_version_bump_is_metadata_but_build_settings_need_tracking
    write('Project.xcconfig', "MARKETING_VERSION = 1.0.0\nCURRENT_PROJECT_VERSION = 5\n")
    @base = commit
    write('Project.xcconfig', "MARKETING_VERSION = 1.0.1\nCURRENT_PROJECT_VERSION = 6\n")
    check(0, /No production change/)
    write('Project.xcconfig', "MARKETING_VERSION = 1.0.1\nCURRENT_PROJECT_VERSION = 6\nSWIFT_VERSION = 5.0\n")
    check(1, /Add a production record/)
  end

  def test_rejects_ambiguous_issue_keys
    issues
    write(PATH, JSON.generate(@record).sub('{', '{"issue":999,'))
    check(1, /Duplicate/)
  end

  private

  def git(*args)
    out, status = Open3.capture2e('git', '-C', @root, *args)
    raise out unless status.success?
    out.strip
  end

  def write(path, data)
    full = File.join(@root, path)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, data)
  end

  def commit
    git('add', '-A')
    git('commit', '-qm', 'fixture', '--allow-empty')
    git('rev-parse', 'HEAD')
  end

  def check(code, message, *flags)
    write('lines.json', JSON.generate(@lines))
    write('.git/info/exclude', "lines.json\ngh\n")
    env = { 'PATH' => "#{@root}:#{ENV.fetch('PATH')}", 'GH_TOKEN' => 'test' }
    out, status = Open3.capture2e(env, RbConfig.ruby, CLI, *flags, '--root', @root, '--base', @base,
                                 '--head', commit, '--branch', 'maintenance/1.0',
                                 '--lines', File.join(@root, 'lines.json'))
    assert_equal code, status.exitstatus, out
    assert_match message, out
  end
end
