#!/usr/bin/env ruby
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require_relative 'prepare'
require_relative 'assets'
require_relative 'approval-entry'
require_relative 'qualification-evidence'

class ReleaseApproval
  class Invalid < StandardError; end

  COMMON = %i[state package inventory_sha256 notes latest].freeze
  COMMANDS = {'review' => [], 'decide' => %i[review_sha256 decision channel approver evidence],
              'verify' => [:record_sha256], 'entry' => [:record_sha256],
              'post' => %i[record_sha256 confirm_entry_sha256]}.freeze
  REFERENCE = %r{\A(?:urn:uuid:[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}|https://github\.com/Folio-Suite/UndoKit/issues/[1-9]\d*#issuecomment-[1-9]\d*)\z}

  def self.run(argv)
    command = argv.shift
    options = {}
    parser = OptionParser.new do |flags|
      flags.banner = "Usage: ruby scripts/release/approval.rb #{COMMANDS.keys.join('|')} [options]"
      (COMMON + [:issue] + COMMANDS.values.flatten).uniq.each do |key|
        flags.on("--#{key.to_s.tr('_', '-')} VALUE") do |value|
          raise Invalid, "duplicate option #{key}" if options.key?(key)
          options[key] = value
        end
      end
      flags.on('-h', '--help') { puts flags; return 0 }
    end
    if %w[-h --help].include?(command)
      puts parser
      return 0
    end
    parser.parse!(argv)
    unless COMMANDS.key?(command) && argv.empty? && (options.keys - [:issue]).sort == (COMMON + COMMANDS[command]).sort
      raise Invalid, parser.to_s
    end
    raise Invalid, 'run release approval only from a trusted local checkout' if ENV.key?('GITHUB_ACTIONS')

    puts JSON.pretty_generate(new(options).execute(command))
    0
  rescue OptionParser::ParseError
    warn 'approval: invalid arguments, see --help'
    1
  rescue Invalid, ReleaseApprovalEntry::Invalid => error
    warn "approval: #{error.message}"
    1
  rescue StandardError => error
    warn "approval: cannot reverify the candidate, assets or live release evidence (#{error.class})"
    1
  end

  def initialize(options)
    @options = options
    @state = options.fetch(:state)
    @package = options.fetch(:package)
    @history = File.join(@state, 'decisions')
    @head = File.join(@state, 'decision-head.sha256')
  end

  def execute(command, publication_tag: nil)
    ReleasePreparation.new(state: @state).with_publication_snapshot(publication_tag: publication_tag) do |candidate, ci, preflight, latest, source|
      plan = release_plan(candidate, ci, preflight, latest)
      current = latest_decision
      review = digest([plan, current && current['recordSHA256']])
      case command
      when 'review'
        {'release' => plan, 'notes' => @notes, 'reviewSHA256' => review}
      when 'decide'
        decide(plan, review, current)
      when 'verify'
        verify!(plan, current)
        return yield(plan, @notes, source) if block_given?

        {'status' => 'approved', 'recordSHA256' => current.fetch('recordSHA256'), 'release' => plan}
      when 'entry', 'post'
        verify!(plan, current)
        entry = ReleaseApprovalEntry.new(@state, plan, current)
        command == 'entry' ? entry.preview : entry.post(@options.fetch(:confirm_entry_sha256))
      end
    end
  end

  # Recovery after a lost publish response is read-only. A published version
  # can no longer satisfy a preflight that requires an unused version/build.
  def recorded_release
    current = latest_decision
    raise Invalid, 'missing publication approval' unless current

    plan = current.fetch('record').fetch('release')
    verify!(plan, current)
    notes = File.read(@options.fetch(:notes))
    unless plan['inventorySHA256'] == @options.fetch(:inventory_sha256) &&
           plan['notesSHA256'] == Digest::SHA256.hexdigest(notes) && plan['issue'] == @options[:issue] &&
           @options[:latest] == (plan['latest'] ? 'yes' : 'no')
      raise Invalid, 'publication inputs differ from the approval'
    end
    inventory, = ReleaseAssets.new(@package).verified_package(plan.fetch('inventorySHA256'))
    raise Invalid, 'published inventory differs from approval' unless inventory['assets'] == plan.fetch('assets')

    [plan, notes]
  end

  private

  def digest(value)
    Digest::SHA256.hexdigest(JSON.generate(value))
  end

  def latest_decision
    raise Invalid, 'invalid decision storage' if File.symlink?(@history) || File.symlink?(@head)
    return unless File.exist?(@history) || File.exist?(@head)

    previous = nil
    Dir.children(@history).sort.each_with_index do |name, index|
      path = File.join(@history, name)
      unless name == format('%08d.json', index + 1) && File.file?(path) && !File.symlink?(path)
        raise Invalid, 'incomplete decision history'
      end
      bytes = File.binread(path)
      record = JSON.parse(bytes)
      expected = previous && previous.fetch('recordSHA256')
      unless record.fetch('previousSHA256') == expected && record.fetch('reviewSHA256') == digest([record.fetch('release'), expected])
        raise Invalid, 'broken decision history'
      end
      previous = {'record' => record, 'recordSHA256' => Digest::SHA256.hexdigest(bytes)}
    end
    unless previous && File.read(@head).strip == previous.fetch('recordSHA256')
      raise Invalid, 'missing or altered latest decision, recover the retained records'
    end
    previous
  end

  def validate_decision!(record)
    unless %w[approve refuse].include?(record['decision']) && %w[cli codex].include?(record['channel']) &&
           record['approver'] == 'ctwelve' && REFERENCE === record['evidence']
      raise Invalid, 'supply an explicit maintainer decision, channel and private receipt UUID or issue comment URL'
    end
  end

  def verify!(plan, current)
    unless current && current.fetch('recordSHA256') == @options.fetch(:record_sha256)
      raise Invalid, 'supply the independently retained digest of the current decision'
    end
    record = current.fetch('record')
    validate_decision!(record)
    unless record['schemaVersion'] == 1 && record['decision'] == 'approve' && record['release'] == plan &&
           record['reviewSHA256'] == digest([plan, record.fetch('previousSHA256')]) &&
           Time.iso8601(record.fetch('decidedAtUTC')).utc?
      raise Invalid, 'no current approval for this release, return to maintainer review'
    end
  end

  def decide(plan, review, current)
    fields = @options.slice(:decision, :channel, :approver, :evidence).transform_keys(&:to_s)
    validate_decision!(fields)
    submitted = @options.fetch(:review_sha256)
    previous = current && current['record']
    if previous && previous['reviewSHA256'] == submitted && previous['release'] == plan &&
       previous.slice(*fields.keys) == fields
      return current
    end
    raise Invalid, 'review is stale, present the release again' unless submitted == review

    record = fields.merge('schemaVersion' => 1, 'decidedAtUTC' => Time.now.utc.iso8601,
                          'release' => plan, 'reviewSHA256' => review,
                          'previousSHA256' => current && current['recordSHA256'])
    Dir.mkdir(@history, 0o700) unless File.directory?(@history)
    path = File.join(@history, format('%08d.json', Dir.children(@history).size + 1))
    File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |file|
      file.write(JSON.pretty_generate(record) + "\n")
      file.fsync
    end
    Tempfile.create('decision-head-', @state) do |head|
      head.puts Digest::SHA256.file(path).hexdigest
      head.fsync
      File.rename(head.path, @head)
    end
    latest_decision
  end

  def release_plan(candidate, ci, preflight, latest)
    inventory, qualification, manifest_sha = ReleaseAssets.new(@package).verified_package(@options.fetch(:inventory_sha256))
    version = inventory.fetch('releaseVersion')
    audit = preflight.fetch('forwardPortAudit')
    branch = qualification.fetch('candidate').fetch('branch')
    unless manifest_sha == candidate.fetch('manifestSHA256') &&
           inventory.fetch('candidateID') == candidate.fetch('candidateID') &&
           audit.fetch('candidate') == {'branch' => branch, 'version' => version, 'commit' => inventory.fetch('sourceCommit')}
      raise Invalid, 'frozen package differs from the prepared candidate'
    end
    issue = @options[:issue]
    raise Invalid, 'use a positive UndoKit issue number' if issue && !/\A[1-9]\d*\z/.match?(issue)
    promote = (ReleaseLines.version_key(version) <=> ReleaseLines.version_key(latest)).positive?
    raise Invalid, 'Latest designation conflicts with the published line' unless @options[:latest] == (promote ? 'yes' : 'no')

    @notes = File.read(@options.fetch(:notes))
    raise Invalid, 'supply reviewed release notes' if @notes.strip.empty?
    checks = qualification.fetch('checks')
    QualificationEvidence.verify_report!(qualification)
    profile = qualification.fetch('profile')
    unless profile == QualificationPolicy.required_profile(audit, branch, profile) &&
           qualification['forwardPorts'] == QualificationPolicy.sanitized_audit(audit)
      raise Invalid, 'qualification differs from the live obligations or accepted runtime limits'
    end
    fixes = audit.fetch('fixes')
    inventory.slice(*ReleaseAssets::IDENTITY, 'assets').merge(
      'repository' => 'Folio-Suite/UndoKit', 'branch' => branch, 'tag' => version, 'latest' => promote,
      'previousLatest' => latest, 'issue' => issue, 'notesSHA256' => Digest::SHA256.hexdigest(@notes),
      'inventorySHA256' => @options.fetch(:inventory_sha256), 'preflightSHA256' => digest(preflight),
      'ci' => ci.slice('id', 'runAttempt'), 'profile' => profile,
      'currentRuntimes' => qualification.fetch('currentRuntimes'),
      'fixes' => fixes.map { |fix| fix.fetch('source').slice('branch', 'issue', 'commit', 'publishedIn') },
      'openObligations' => pending(fixes),
      'qualifications' => checks.to_h { |check| [check.fetch('check'), check.fetch('status')] },
      'limits' => checks.select { |check| check.key?('limitation') }.map { |check| check.slice('check', 'limitation', 'authority') }
    )
  end

  def pending(fixes)
    fixes.flat_map do |fix|
      fix.fetch('destinations').select { |entry| entry['status'] == 'pending' }.map do |entry|
        entry.slice('branch', 'issue', 'requiredBy').merge('sourceIssue' => fix.dig('source', 'issue'))
      end
    end
  end
end

exit ReleaseApproval.run(ARGV) if $PROGRAM_NAME == __FILE__
