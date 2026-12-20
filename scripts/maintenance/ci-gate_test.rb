# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'json'
require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'tmpdir'

class CIGateTest < Minitest::Test
  SHA = 'a' * 40
  CLI = File.expand_path('ci-gate.rb', __dir__)

  def setup
    @outputs = { 'sha' => SHA, 'mode' => 'focused', 'rule' => 'local-documentation', 'checks' => '["prose"]' }
    @needs = { 'classify' => { 'result' => 'success', 'outputs' => @outputs },
               'prose' => { 'result' => 'success' } }
    %w[docc guides maintenance package ios records].each { |job| @needs[job] = { 'result' => 'skipped' } }
  end

  def run_gate(patch: 'false', summary: nil, event: 'pull_request')
    env = { 'NEEDS_JSON' => JSON.generate(@needs), 'EXPECTED_SHA' => SHA,
            'PATCH' => patch, 'GITHUB_STEP_SUMMARY' => summary, 'GITHUB_EVENT_NAME' => event }
    output, status = Open3.capture2e(env, RbConfig.ruby, CLI)
    [status.success?, output]
  end

  def test_local_qa_keeps_patch_records_and_may_never_satisfy_a_candidate_dispatch
    @outputs.merge!('mode' => 'local', 'rule' => 'local-qa', 'checks' => '[]')
    @needs['prose']['result'] = 'skipped'
    assert run_gate.first
    refute run_gate(event: 'workflow_dispatch').first
    refute run_gate(patch: 'true').first
    @needs['records']['result'] = 'success'
    assert run_gate(patch: 'true').first
    @outputs.merge!('mode' => 'focused', 'rule' => 'local-documentation', 'checks' => '["prose"]')
    refute run_gate(patch: 'true').first
    @needs['prose']['result'] = 'success'
    assert run_gate(patch: 'true').first
    refute run_gate(patch: 'true', event: 'workflow_dispatch').first
  end

  def test_prose_reports_deliberate_skips
    Dir.mktmpdir do |dir|
      summary = File.join(dir, 'summary')
      success, output = run_gate(summary: summary)
      assert success, output
      assert_equal output, File.read(summary)
      assert_match(/package.*skipped.*local-documentation/, output)
    end
  end

  def test_full_patch_requires_all_native_and_package_checks_and_records
    @outputs.merge!('mode' => 'full', 'rule' => 'mixed-or-uncertain', 'checks' => '["full"]')
    @needs['prose']['result'] = 'skipped'
    %w[maintenance package ios records].each { |job| @needs[job]['result'] = 'success' }
    success, output = run_gate(patch: 'true')
    assert success, output
    %w[failure skipped cancelled].each do |result|
      @needs['package']['result'] = result
      refute run_gate(patch: 'true').first, result
    end
    @needs['package']['result'] = 'success'
    @needs['records']['result'] = 'skipped'
    refute run_gate(patch: 'true').first
  end

  def test_full_runs_require_each_consumer_job_even_when_every_other_job_passes
    @outputs.merge!('mode' => 'full', 'rule' => 'ci-policy', 'checks' => '["full"]')
    @needs['prose']['result'] = 'skipped'
    %w[maintenance package ios].each { |job| @needs[job]['result'] = 'success' }
    assert run_gate.first

    %w[maintenance ios package].each do |name|
      success = @needs.delete(name)
      [nil, 'failure', 'cancelled', 'skipped'].each do |result|
        @needs[name] = { 'result' => result } if result
        passed, report = run_gate
        refute passed
        assert_includes report, "#{name} — #{result || 'missing'} (expected success"
      end
      @needs[name] = success
    end
  end

  def test_local_preview_rules_cannot_stand_in_for_hosted_classification
    @outputs['rule'] = 'plain-prose'
    refute run_gate.first
    @outputs.merge!('rule' => 'docc-and-guide-example', 'checks' => '["prose","docc","guide-examples"]')
    @needs['docc']['result'] = 'success'
    @needs['guides']['result'] = 'success'
    refute run_gate.first
  end

  def test_only_hosted_pr_rules_can_select_the_full_pr_suite
    @outputs.merge!('mode' => 'full', 'checks' => '["full"]')
    @needs['prose']['result'] = 'skipped'
    %w[maintenance package ios].each { |job| @needs[job]['result'] = 'success' }
    %w[external-contribution mixed-or-uncertain ci-policy release-inputs untrusted-range].each do |rule|
      @outputs['rule'] = rule
      assert run_gate.first, rule
    end
    refute run_gate(event: 'push').first
    %w[release-candidate local-qa unknown].each do |rule|
      @outputs['rule'] = rule
      refute run_gate.first, rule
    end
  end

  def test_release_also_requires_documentation_and_executable_guides
    @outputs.merge!('mode' => 'full', 'rule' => 'release-candidate', 'checks' => '["full"]')
    @needs['prose']['result'] = 'skipped'
    %w[maintenance package ios].each { |job| @needs[job]['result'] = 'success' }
    refute run_gate(event: 'workflow_dispatch').first
    @outputs['checks'] = '["full","docc","guide-examples"]'
    refute run_gate(event: 'workflow_dispatch').first
    @needs['docc']['result'] = 'success'
    refute run_gate(event: 'workflow_dispatch').first
    @needs['guides']['result'] = 'success'
    assert run_gate(event: 'workflow_dispatch').first
  end

  def test_invalid_classification_cannot_pass
    { 'mode' => 'unknown', 'checks' => '[]', 'rule' => 'guide-example', 'sha' => 'b' * 40 }.each do |key, value|
      previous = @outputs[key]
      @outputs[key] = value
      refute run_gate.first, key
      @outputs[key] = previous
    end
    refute run_gate(patch: '').first
    @needs['classify']['result'] = 'failure'
    refute run_gate.first
    @needs.delete('classify')
    success, output = run_gate
    refute success
    assert_match(/missing.*classify/i, output)
  end

  def test_missing_dependency_is_reported_even_when_another_job_failed
    @needs.delete('prose')
    success, output = run_gate
    refute success
    assert_match(/prose.*missing/, output)
    @needs['maintenance']['result'] = 'failure'
    _success, output = run_gate
    assert_match(/maintenance.*failure/, output)
    assert_match(/prose.*missing/, output)
  end

  def test_failure_before_classification_reports_each_job
    @needs['classify'] = { 'result' => 'failure', 'outputs' => {} }
    @needs['prose']['result'] = 'skipped'
    success, output = run_gate
    refute success
    assert_match(/classify.*failure/, output)
    assert_match(/prose.*skipped/, output)
  end
end
