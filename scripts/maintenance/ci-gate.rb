# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'json'

FOCUSED = {
  'local-documentation' => %w[prose],
  'plain-prose' => %w[prose],
  'guide-example' => %w[prose guide-examples],
  'docc-documentation' => %w[prose docc],
  'docc-and-guide-example' => %w[prose docc guide-examples]
}.freeze

def selection(outputs)
  expected = ENV.fetch('EXPECTED_SHA')
  raise 'Missing or stale classification SHA' unless expected.match?(/\A[0-9a-f]{40}\z/) && outputs['sha'] == expected

  rule = outputs.fetch('rule')
  checks = JSON.parse(outputs.fetch('checks'))
  event = ENV.fetch('GITHUB_EVENT_NAME')
  if event == 'workflow_dispatch'
    unless rule == 'release-candidate' && outputs['mode'] == 'full' && checks == %w[full docc guide-examples]
      raise 'A candidate dispatch requires full release checks'
    end
    jobs = %w[maintenance package ios docc guides]
  elsif outputs['mode'] == 'full' && checks == ['full'] && /\A[a-z][a-z0-9-]*\z/ === rule
    jobs = %w[maintenance package ios]
  elsif event == 'pull_request' && outputs['mode'] == 'local' && rule == 'local-qa' && checks == []
    jobs = []
  elsif outputs['mode'] == 'focused' && FOCUSED.key?(rule) && FOCUSED[rule] == checks
    jobs = checks.map { |check| check == 'guide-examples' ? 'guides' : check }
  else
    raise 'Invalid classification rule or checks'
  end
  patch = ENV.fetch('PATCH')
  raise 'Expected PATCH=true or PATCH=false' unless %w[true false].include?(patch)

  jobs << 'records' if patch == 'true'
  jobs << 'classify'
  [jobs, rule]
end

JOBS = %w[classify prose docc guides maintenance package ios records].freeze

report = ['## UndoKit CI', '']
begin
  needs = JSON.parse(ENV.fetch('NEEDS_JSON'))
  raise 'Missing classify job' unless needs.is_a?(Hash) && needs['classify'].is_a?(Hash)
  raise 'Unexpected workflow dependency' unless (needs.keys - JOBS).empty?

  selected, rule = selection(needs.fetch('classify').fetch('outputs'))
rescue JSON::ParserError, KeyError, TypeError, NoMethodError
  report << 'Missing or malformed workflow inputs'
rescue RuntimeError => error
  report << error.message
end

passed = !selected.nil?
JOBS.each do |name|
  job = needs[name] if needs.is_a?(Hash)
  actual = job.is_a?(Hash) ? job['result'] : nil
  actual = 'missing' unless %w[success failure cancelled skipped].include?(actual)
  unless selected
    report << "- #{name} — #{actual} (invalid selection)"
    next
  end

  expected = selected.include?(name) ? 'success' : 'skipped'
  passed = false unless actual == expected
  reason = name == 'records' ? "PATCH=#{ENV.fetch('PATCH')}" : rule
  report << "- #{name} — #{actual} (expected #{expected} under #{reason})"
end

report << '' << (passed ? 'Passed' : 'Failed')
puts report
File.open(ENV['GITHUB_STEP_SUMMARY'], 'a') { |file| file.puts report } if ENV['GITHUB_STEP_SUMMARY']
exit passed
