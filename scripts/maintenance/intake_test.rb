# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'json'
require 'minitest/autorun'
require 'yaml'
require_relative 'milestone-plan'

class IntakeTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  TRIAGE = %w[needs-triage needs-info ready-for-agent ready-for-human wontfix].freeze

  def test_templates_assign_only_their_work_type_and_triage_labels
    labels = repository_config('labels').fetch('labels').map { |label| label.fetch('name') }
    %w[bug_report feature_request].zip(%w[bug enhancement]).each do |template, type|
      metadata, body = template_parts(File.join(ROOT, ".github/ISSUE_TEMPLATE/#{template}.md"))
      assert_equal [type, 'needs-triage'], metadata.fetch('labels').split(',').map(&:strip)
      assert_equal '', metadata.fetch('assignees')
      assert_equal '', metadata.fetch('milestone', '')
      assert_equal '', metadata.fetch('priority', '')
      assert_includes labels, type
      assert_includes labels, 'needs-triage'
      assert_match(/SECURITY\.md/, body)
      assert_match(/sanitized/i, body)
    end
  end

  def test_standard_label_contract_preserves_specialist_labels
    labels = repository_config('labels').fetch('labels')
    names = labels.map { |label| label.fetch('name') }
    assert_equal names.uniq, names
    standard = TRIAGE + %w[bug enhancement documentation maintenance infrastructure
                          forward-port backport release-blocker priority:critical priority:high priority:normal priority:low]
    assert_equal standard.sort, names.sort
    labels.each do |label|
      assert_match(/\A[0-9a-f]{6}\z/i, label.fetch('color'))
      refute_empty label.fetch('description').strip
    end
  end

  def test_exact_version_milestones_follow_release_lines_and_keep_closed_versions_closed
    config = repository_config('milestones')
    assert_equal true, config.fetch('preserveClosed')
    milestones = config.fetch('milestones')
    titles = milestones.map { |milestone| milestone.fetch('title') }
    assert_equal titles.uniq, titles
    milestones.each do |milestone|
      assert_includes %w[open closed], milestone.fetch('state')
      assert_match(/\A\d+\.\d+\.\d+\z/, milestone.fetch('title'))
    end
    targets = repository_config('release-lines').fetch('lines').map { |line| line['targetVersion'] }.compact
    planned = MilestonePlan.open_targets(config, [])
    assert_equal targets.sort, planned.map { |milestone| milestone.fetch('title') }.sort
  end

  def test_a_stale_plan_cannot_reopen_a_closed_milestone
    config = repository_config('milestones')
    closed = { 'title' => '1.0.0', 'state' => 'closed' }
    config['milestones'] << closed.merge('state' => 'open')
    error = assert_raises(ArgumentError) { MilestonePlan.open_targets(config, [closed]) }
    assert_includes error.message, '1.0.0'
  end

  def test_pull_request_template_links_issue_checks_and_maintenance_record
    body = File.read(File.join(ROOT, '.github/pull_request_template.md'))
    assert_match(/Refs #/, body)
    refute_match(/Closes #/, body)
    assert_match(/checks/i, body)
    assert_match(/maintenance record/i, body)
  end

  private

  def repository_config(name)
    config = JSON.parse(File.read(File.join(ROOT, '.github/repository', "#{name}.json")))
    assert_equal 1, config.fetch('schemaVersion')
    config
  end

  def template_parts(path)
    text = File.read(path)
    match = text.match(/\A---\s*\n(.*?)\n---\s*\n(.*)\z/m) or flunk("Missing YAML front matter in #{path}")
    [YAML.safe_load(match[1]), match[2]]
  end
end
