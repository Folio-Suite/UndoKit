# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'tmpdir'
require 'time'
require_relative 'preparation-fixture'
require_relative 'qualification-fixture'

module ApprovalFixture
  include PreparationFixture
  include QualificationFixture

  def setup
    @root = Dir.mktmpdir('undokit-approval-')
    @state = File.join(@root, 'preparation')
    @package = File.join(@root, 'package')
    @notes = File.join(@root, 'notes.md')
    File.write(@notes, "Fix history recovery.\n")
    @options, @env = preparation_fixture(@root)
    @env['GITHUB_ACTIONS'] = nil
    @tools = File.dirname(@options.fetch(:command))
    # Only this disposable copy accepts simulated evidence. The real tools
    # intentionally have no switch to authorize rehearsal qualifications.
    File.open(File.join(@tools, 'qualification-policy.rb'), 'a') do |policy|
      policy.puts <<~RUBY
        module QualificationPolicy
          def self.evidence_mode
            'simulated'
          end
        end
      RUBY
    end
    @snapshot = @env.fetch('UNDOKIT_PREFLIGHT_FIXTURE')
  end

  def prepare_release
    output, status = prepare_command('prepare', @options, @state, @env)
    assert status.success?, output
    @prepared = JSON.parse(output)
    qualify_and_freeze
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  private

  EVIDENCE = 'urn:uuid:12345678-1234-4321-9876-123456789abc'

  def decision(review, channel, choice = 'approve')
    ['--review-sha256', review.fetch('reviewSHA256'), '--decision', choice,
     '--approver', 'ctwelve', '--channel', channel, '--evidence', EVIDENCE]
  end

  def qualify_and_freeze
    output = File.join(@root, 'qualification')
    options = @options.merge(branch: @options.fetch(:branch, 'main'), candidate: @prepared.fetch('candidate'), output: output,
                             manifest_sha256: @prepared.fetch('manifestSHA256'), environment: @env)
    releases = File.join(@root, 'releases.json')
    File.write(releases, JSON.generate(JSON.parse(File.read(@snapshot)).fetch('releases')))
    _, error, status = qualify_command(options, '--releases', releases, '--reviews', File.join(@root, 'reviews.json'),
                                      '--current-macos', '27.2', '--current-ios', '27.2', '--current-ipados', '27.2')
    assert_equal 1, status.exitstatus, error
    # Only the outcomes are synthetic. Retain the actual CLI identities and archive bytes.
    report = qualification_report(options)
    report.merge!('readyForApproval' => true, 'mode' => 'simulated', 'result' => 'passed')
    assert_equal 'pass', report.dig('forwardPorts', 'status')
    report['checks'].each do |check|
      next unless check['required']

      name = check.fetch('check')
      platform = case name
                 when /\Aipad/ then 'iPadOS'
                 when /\Aiphone/, 'native-ios-debug', 'mobile-interruption', 'scale-ios' then 'iOS'
                 else 'macOS'
                 end
      version = name.end_with?('-floor') ? (platform == 'macOS' ? '14.7' : '17.5') : '27.2'
      check.merge!('status' => 'passed', 'toolchain' => report.dig('candidate', 'toolchain'),
                   'environment' => {'platform' => platform, 'osVersion' => version, 'osBuild' => '27B52',
                                     'execution' => 'hardware', 'architecture' => 'arm64'})
    end
    qualification = File.join(output, 'qualification.json')
    File.write(qualification, JSON.pretty_generate(report))
    text, result = Open3.capture2e(@env, RbConfig.ruby, File.join(@tools, 'assets.rb'), 'freeze',
                                  '--candidate', options[:candidate], '--manifest-sha256', options[:manifest_sha256],
                                  '--qualification', qualification, '--qualification-sha256', Digest::SHA256.file(qualification).hexdigest,
                                  '--output', @package)
    assert result.success?, text
    @inventory = File.join(@package, 'inventory.json')
    @digest = Digest::SHA256.file(@inventory).hexdigest
  end

  def approval_inputs(state, latest, issue)
    ['--state', state, '--package', @package, '--inventory-sha256', @digest,
     '--notes', @notes, '--latest', latest, '--issue', issue]
  end

  def invoke(command, *extra, latest: 'yes', issue: '92')
    Open3.capture2e(@env, RbConfig.ruby, File.join(@tools, 'approval.rb'), command,
                    *approval_inputs(@state, latest, issue), *extra)
  end

  def success(command, *args)
    output, status = invoke(command, *args)
    assert status.success?, output
    JSON.parse(output)
  end
end
