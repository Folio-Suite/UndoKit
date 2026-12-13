#!/usr/bin/env ruby
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require_relative 'candidate'
require_relative 'qualification-policy'
require_relative 'qualification-evidence'
require_relative 'forward-port-audit'

class ReleaseQualification
  class Invalid < StandardError; end

  SHA = /\A[0-9a-f]{64}\z/.freeze
  VERSION = /\A(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\z/.freeze
  BRANCH = %r{\A(?:main|maintenance/(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*))\z}.freeze
  PROFILES = %w[standard recovery-patch].freeze
  REQUIRED_OPTIONS = %i[source branch candidate manifest_sha256 output].freeze

  def self.run(argv)
    options = {profile: 'standard', run: []}
    parser = OptionParser.new do |flags|
      flags.banner = 'Usage: scripts/release/qualify.rb --source DIR --branch BRANCH --candidate DIR --manifest-sha256 SHA --output NEW_DIR [options]'
      (REQUIRED_OPTIONS + %i[profile evidence releases reviews current_macos current_ios current_ipados]).each do |name|
        flags.on("--#{name.to_s.tr('_', '-')} VALUE") { |value| options[name] = value }
      end
      flags.on('--run CHECK', 'Repeat for each selected check or use all.') { |value| options.fetch(:run) << value }
      flags.on('--reviewed-waiver SHA256', 'Independently reviewed physical waiver decision digest.') { |value| options[:reviewed_waiver] = value }
      flags.on('-h', '--help') { puts flags; return 0 }
    end
    parser.parse!(argv)
    missing = REQUIRED_OPTIONS - options.keys
    raise Invalid, "supply #{missing.map { |name| "--#{name.to_s.tr('_', '-')}" }.join(', ')}" unless missing.empty?
    raise Invalid, 'unexpected positional arguments' unless argv.empty?
    raise Invalid, 'profile must be standard or recovery-patch' unless PROFILES.include?(options[:profile])
    if options[:reviewed_waiver] && !SHA.match?(options[:reviewed_waiver])
      raise Invalid, '--reviewed-waiver must contain a lowercase SHA-256 digest'
    end

    ENV['GIT_OPTIONAL_LOCKS'] = '0'
    ENV['GIT_NO_REPLACE_OBJECTS'] = '1'
    new(options).collect
  rescue Invalid, QualificationEvidence::Invalid, OptionParser::ParseError => error
    warn "qualify: #{error.message}"
    2
  rescue ArgumentError, JSON::ParserError, KeyError, SystemCallError => error
    warn "qualify: invalid or unreadable candidate/source/evidence input (#{error.class})"
    2
  end

  def initialize(options)
    @options = options
  end

  def collect
    @source = File.realpath(@options.fetch(:source))
    @root = File.realpath(@options.fetch(:candidate))
    @candidate = candidate_identity!
    source!
    output = output_path!
    targets = runtime_targets
    if @options.key?(:releases) != @options.key?(:reviews)
      raise Invalid, 'supply both --releases and --reviews for the forward-port audit'
    end
    requested = @options.fetch(:run)
    requested = QualificationPolicy::LOCAL_CHECKS.keys if requested == ['all']
    unless (requested - QualificationPolicy::LOCAL_CHECKS.keys).empty?
      raise Invalid, 'run checks must name supported repeatable checks or use all on its own'
    end
    Dir.mkdir(output, 0o700)
    @private = File.join(output, 'private')
    Dir.mkdir(@private, 0o700)
    local_results = run_checks(requested.uniq)
    audit = forward_port_audit
    profile = recovery_patch?(audit) ? 'recovery-patch' : @options.fetch(:profile)
    checks = QualificationEvidence.new(candidate: @candidate, checks: QualificationPolicy.checks(profile),
                                       targets: targets, private_directory: @private, reviewed_waiver: @options[:reviewed_waiver])
                                  .collect(@options[:evidence], local_results)
    unless candidate_identity! == @candidate
      raise Invalid, 'retained candidate changed during qualification'
    end
    source!
    report = {
      'schemaVersion' => 1,
      'candidate' => @candidate,
      'profile' => profile,
      'currentRuntimes' => targets,
      'readyForApproval' => audit['status'] == 'pass' && checks.all? { |check| !check['required'] || check['status'] == 'passed' },
      'forwardPorts' => sanitized_audit(audit),
      'checks' => checks
    }
    report_path = File.join(output, 'qualification.json')
    UndoKitCandidate.write_json(report_path, report)
    File.write(File.join(output, 'review-summary.md'), summary(report, Digest::SHA256.file(report_path).hexdigest))
    if report.fetch('readyForApproval')
      puts 'Qualification is ready for maintainer review. See qualification.json and review-summary.md.'
      return 0
    end

    puts 'Qualification is blocked. See qualification.json and review-summary.md.'
    1
  end

  private

  def runtime_targets
    {'macOS' => [:current_macos, 14], 'iOS' => [:current_ios, 17], 'iPadOS' => [:current_ipados, 17]}.each_with_object({}) do |(platform, (option, floor)), selected|
      version = @options[option]
      next unless version

      unless /\A\d+(?:\.\d+){0,2}\z/.match?(version) && version.split('.').first.to_i > floor
        raise Invalid, "selected current #{platform} runtime must identify a version newer than the floor"
      end
      selected[platform] = version
    end
  end

  def run_checks(requested)
    receipts = []
    unless requested.empty?
      require_relative 'qualification-runners'
      directory = File.join(@private, 'runners')
      Dir.mkdir(directory, 0o700)
      receipts = QualificationRunners.new(source: @source, candidate: @root, output: directory).run(requested)
      UndoKitCandidate.write_json(File.join(@private, 'repeatable-results.json'), {
        'candidate' => @candidate, 'checks' => receipts
      })
    end
    receipts
  end

  def forward_port_audit
    return {'status' => 'missing', 'fixes' => [], 'historyErrors' => []} unless @options[:releases]

    audit = ForwardPortAudit.new(root: @source, ref_prefix: 'refs/remotes/origin',
                                branch: @candidate.fetch('branch'), version: @candidate.fetch('releaseVersion'),
                                commit: @candidate.fetch('sourceCommit'), releases: @options.fetch(:releases),
                                reviews: @options.fetch(:reviews)).check
    UndoKitCandidate.write_json(File.join(@private, 'forward-port-audit.json'), audit)
    audit
  end

  def recovery_patch?(audit)
    audit.fetch('fixes').any? do |fix|
      source = fix.fetch('source')
      source['issue'] == 127 && source['publishedIn'].nil? && source['branch'] == @candidate['branch']
    end
  end

  def sanitized_audit(audit)
    destinations = audit.fetch('fixes').flat_map do |fix|
      source_issue = fix.fetch('source').fetch('issue')
      fix.fetch('destinations').map do |destination|
        entry = destination.slice('requiredBy', 'branch', 'status')
        if source_issue.is_a?(Integer)
          entry['sourceIssue'] = source_issue
          entry['issue'] = destination['issue'] if destination['issue'].is_a?(Integer)
        end
        entry['evidenceKind'] = destination.dig('evidence', 'kind') if %w[satisfied inapplicable].include?(destination['status'])
        entry
      end
    end
    {'status' => audit.fetch('status'), 'historyErrorCount' => audit.fetch('historyErrors').size, 'destinations' => destinations}
  end

  def candidate_identity!
    path = File.join(@root, 'manifest.json')
    manifest_bytes = File.binread(path)
    manifest_sha = Digest::SHA256.hexdigest(manifest_bytes)
    unless manifest_sha == @options.fetch(:manifest_sha256) &&
           File.read(File.join(@root, 'manifest.sha256')).split.first == manifest_sha
      raise Invalid, 'retained manifest differs from the independently supplied candidate hash'
    end

    manifest = JSON.parse(manifest_bytes)
    if manifest.fetch('schemaVersion') != 1 || File.exist?(File.join(@root, 'preparation-failure.json'))
      raise Invalid, 'candidate preparation did not retain a completed manifest'
    end
    release_version = manifest.fetch('releaseVersion')
    build_number = manifest.fetch('frameworkBuildNumber')
    source_commit = manifest.fetch('sourceCommit')
    unless VERSION.match?(release_version) && /\A[1-9][0-9]*\z/.match?(build_number) &&
           /\A[0-9a-f]{40}\z/.match?(source_commit) && manifest.fetch('configuration') == 'Release'
      raise Invalid, 'invalid candidate source, version, build number or configuration'
    end
    archive = UndoKitCandidate.child!(@root, manifest.fetch('archivePath'))
    archive_sha = Digest::SHA256.file(archive).hexdigest
    raise Invalid, 'retained archive differs from the original candidate ZIP' unless archive_sha == manifest.fetch('archiveSHA256')

    documentation = manifest.fetch('documentation').slice('archiveTreeSHA256', 'siteTreeSHA256', 'producerSHA256')
    unless documentation.size == 3 && documentation.values.all? { |value| SHA.match?(value) }
      raise Invalid, 'invalid staged documentation identity'
    end
    identity = [release_version, build_number, source_commit, archive_sha, documentation.fetch('siteTreeSHA256')]
    unless Digest::SHA256.hexdigest(identity.join("\0")) == manifest.fetch('candidateID')
      raise Invalid, 'retained candidate ID does not bind the source, archive and staged documentation'
    end

    bundle = UndoKitCandidate.child!(@root, manifest.fetch('xcframeworkPath'))
    unless UndoKitCandidate.safe_tree!(bundle) == manifest.fetch('signedXCFrameworkTreeSHA256') &&
           UndoKitCandidate.safe_tree!(File.join(@root, 'inputs')) == manifest.fetch('inputsTreeSHA256')
      raise Invalid, 'retained XCFramework bundle or candidate inputs changed'
    end
    {'branch' => @options.fetch(:branch), 'sourceCommit' => source_commit, 'releaseVersion' => release_version,
     'frameworkBuildNumber' => build_number, 'candidateID' => manifest.fetch('candidateID'), 'manifestSHA256' => manifest_sha,
     'archiveSHA256' => archive_sha, 'documentation' => documentation, 'configuration' => manifest.fetch('configuration'),
     'toolchain' => candidate_toolchain(manifest)}
  end

  def candidate_toolchain(manifest)
    toolchain = manifest.fetch('toolchain')
    xcode = toolchain.fetch('xcodebuildVersion').join("\n")
    swift = toolchain.fetch('swiftVersion').join("\n")
    QualificationPolicy.toolchain(xcode, swift)
  rescue ArgumentError
    raise Invalid, 'candidate manifest omits the pinned Xcode and Swift toolchain'
  end

  def source!
    branch = @candidate.fetch('branch')
    raise Invalid, 'invalid source branch' unless BRANCH.match?(branch)

    root = UndoKitCandidate.capture('git', '-C', @source, 'rev-parse', '--show-toplevel').strip
    unless File.realpath(root) == @source &&
           UndoKitCandidate.capture('git', '-C', @source, 'symbolic-ref', '--short', 'HEAD').strip == branch
      raise Invalid, 'source checkout must be on the selected candidate branch'
    end
    UndoKitCandidate.source!(source: @source, commit: @candidate.fetch('sourceCommit'))
  end

  def output_path!
    path = File.expand_path(@options.fetch(:output))
    path = File.join(File.realpath(File.dirname(path)), File.basename(path))
    if File.exist?(path) || File.symlink?(path)
      raise Invalid, 'output already exists; choose a fresh directory'
    end
    if [@source, @root].any? { |root| path.start_with?(root + '/') }
      raise Invalid, 'output directory must be outside the source and candidate'
    end
    path
  end

  def summary(report, report_sha)
    candidate = report.fetch('candidate')
    decision = report['readyForApproval'] ? 'Ready for maintainer review.' : 'Blocked by missing or failed qualification evidence.'
    lines = ['# Release qualification', '', "**Candidate** #{candidate.fetch('candidateID')}",
             "**Version and build** #{candidate.fetch('releaseVersion')} build #{candidate.fetch('frameworkBuildNumber')}",
             "**Source** #{candidate.fetch('sourceCommit')}", "**Manifest SHA-256** #{candidate.fetch('manifestSHA256')}",
             "**ZIP SHA-256** #{candidate.fetch('archiveSHA256')}", "**Qualification SHA-256** #{report_sha}", '',
             "**Decision** #{decision}", "**Profile** #{report.fetch('profile')}", '',
             '| Check | Result | Method | Required |', '| --- | --- | --- | --- |']
    report.fetch('checks').each do |check|
      disposition = check.fetch('status')
      disposition += " (#{check['reason']})" if check['reason']
      lines << "| `#{check.fetch('check')}` | #{disposition} | #{check.fetch('classification')} | #{check.fetch('required') ? 'Yes' : 'No'} |"
    end
    audit = report.fetch('forwardPorts')
    lines.concat(['', "## Forward-port audit", '', "Result **#{audit.fetch('status')}**."])
    audit.fetch('destinations').each do |destination|
      issue = destination['sourceIssue'] ? "Issue ##{destination['sourceIssue']}" : 'Private obligation'
      lines << "- #{issue} for #{destination.fetch('requiredBy')} on `#{destination.fetch('branch')}` is #{destination.fetch('status')}."
    end
    accepted = report.fetch('checks').select { |check| check['status'] == 'waived' }
    lines.concat(['', '## Accepted limitations', ''])
    accepted.each do |check|
      lines << "- #{check.fetch('limitation')} [Authority](#{check.fetch('authority')})"
    end
    lines.join("\n") + "\n"
  end
end

exit ReleaseQualification.run(ARGV) if $PROGRAM_NAME == __FILE__
