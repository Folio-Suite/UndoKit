# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'json'
require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'tmpdir'

class MaintenanceBootstrapTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  SCRIPT = File.join(__dir__, 'bootstrap.rb')
  RELEASE = 'e77cb0969bf62cac0e577af2b0f3a1b15a92c132'.freeze

  def test_exports_reviewed_maintenance_without_future_work
    Dir.mktmpdir do |output|
      message, status = bootstrap('export', '--output', output)
      assert status.success?, message

      assert File.file?(File.join(output, '.github/repository/settings.json'))
      assert File.file?(File.join(output, 'scripts/maintenance/milestone-plan.rb'))
      assert File.file?(File.join(output, 'scripts/repository/settings_test.rb'))
      assert File.file?(File.join(output, 'scripts/maintenance/ci-gate.rb'))
      registry = JSON.parse(File.read(File.join(output, '.github/repository/release-lines.json')))
      assert_equal '1.0.0', registry.fetch('lines').first.fetch('publishedVersion')
      refute registry.fetch('lines').first.key?('pendingBranchCreation')
      refute File.exist?(File.join(output, 'Project.xcconfig'))
      refute File.exist?(File.join(output, 'CONTEXT.md'))
      refute File.exist?(File.join(output, 'docs/adr/0010-private-module-ownership.md'))
      refute File.exist?(File.join(output, 'scripts/release/forward-port-audit.rb'))
      refute File.exist?(File.join(output, 'scripts/release/prepare.rb'))

      workflow = File.read(File.join(output, '.github/workflows/ci.yml'))
      assert_includes workflow, 'ruby scripts/maintenance/intake_test.rb'
      assert_includes workflow, 'ruby scripts/repository/settings_test.rb'
      refute_match(/forward-port-audit_test|preflight_test|prepare_test/, workflow)
      %w[scripts/README.md docs/release-preparation.md docs/maintenance/forward-ports.md].each do |path|
        refute_match(/forward-port-audit\.md|candidate-preparation\.md/, File.read(File.join(output, path)))
      end
    end
  end

  def test_checks_a_reviewed_bootstrap_against_the_release
    with_bootstrap_commit do |repository, head|
      message, status = bootstrap('check', '--head', head, root: repository)
      assert status.success?, message
      assert_includes message, RELEASE
      assert_includes message, head
    end
  end

  def test_accepts_a_reviewed_merge_commit
    with_bootstrap_commit do |repository, head|
      tree = git(repository, 'rev-parse', "#{head}^{tree}")
      merge = git(repository, 'commit-tree', tree, '-p', RELEASE, '-p', head, '-m', 'Merge bootstrap PR')
      message, status = bootstrap('check', '--head', merge, root: repository)
      assert status.success?, message
    end
  end

  def test_rejects_an_exported_tree_rooted_at_main
    with_bootstrap_commit do |repository, head|
      main = 'f08da13bea86d056a4c35b924bb51b5025056bd6'
      tree = git(repository, 'rev-parse', "#{head}^{tree}")
      conflicting = git(repository, 'commit-tree', tree, '-p', main, '-m', 'Bring main history into 1.0')
      message, status = bootstrap('check', '--head', conflicting, root: repository)
      refute status.success?, message
      assert_match(/Unexpected bootstrap paths/, message)
    end
  end

  def test_rejects_an_unrelated_merge_parent_even_with_the_correct_tree
    with_bootstrap_commit do |repository, head|
      older = git(repository, 'rev-parse', "#{RELEASE}^1")
      tree = git(repository, 'rev-parse', "#{head}^{tree}")
      sibling = git(repository, 'commit-tree', tree, '-p', older, '-m', 'Unrelated history')
      merge = git(repository, 'commit-tree', tree, '-p', head, '-p', sibling, '-m', 'Merge unrelated history')
      message, status = bootstrap('check', '--head', merge, root: repository)
      refute status.success?, message
      assert_match(/Stop and inspect the branch ancestry/, message)
    end
  end

  def test_rejects_an_edited_workflow_in_an_allowed_path
    with_bootstrap_commit do |repository, head, output|
      workflow = '.github/workflows/ci.yml'
      File.open(File.join(output, workflow), 'a') { |file| file.puts('# Unreviewed change') }
      git(repository, "--work-tree=#{output}", 'add', workflow)
      edited = git(repository, 'commit-tree', git(repository, 'write-tree'), '-p', head, '-m', 'Change workflow')
      message, status = bootstrap('check', '--head', edited, root: repository)
      refute status.success?, message
      assert_includes message, "Bootstrap contents or modes differ from review: #{workflow}"
    end
  end

  def test_rejects_a_nonempty_export_directory
    Dir.mktmpdir do |output|
      existing = File.join(output, 'contents')
      File.write(existing, 'already present')
      message, status = bootstrap('export', '--output', output)
      refute status.success?, message
      assert_includes message, 'existing empty output directory'
      assert_equal ['contents'], Dir.children(output)
      assert_equal 'already present', File.read(existing)
    end
  end

  private

  def with_bootstrap_commit
    Dir.mktmpdir('undokit-bootstrap-') do |directory|
      repository = File.join(directory, 'repository')
      output = File.join(directory, 'output')
      git(directory, 'clone', '-q', '--shared', '--bare', ROOT, repository)
      Dir.mkdir(output)
      message, status = bootstrap('export', '--output', output, root: repository)
      assert status.success?, message
      git(repository, 'read-tree', RELEASE)
      git(repository, "--work-tree=#{output}", 'add', '--ignore-removal', '.')
      head = git(repository, 'commit-tree', git(repository, 'write-tree'), '-p', RELEASE, '-m', 'Reviewed maintenance bootstrap')
      yield repository, head, output
    end
  end

  def bootstrap(*arguments, root: ROOT)
    Open3.capture2e(RbConfig.ruby, SCRIPT, *arguments, chdir: root)
  end

  def git(root, *arguments)
    output, status = Open3.capture2e('git', '-c', 'commit.gpgsign=false', '-c', 'user.name=Fixture',
                                    '-c', 'user.email=fixture@example.invalid', *arguments, chdir: root)
    raise output unless status.success?

    output.strip
  end
end
