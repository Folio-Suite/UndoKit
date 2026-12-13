#!/usr/bin/env ruby
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require_relative '../maintenance/forward-ports'
require_relative 'forward-port-audit-reviews'

class ForwardPortAudit
  class Incomplete < StandardError; end

  REGISTRY = '.github/repository/release-lines.json'.freeze

  def initialize(options)
    @root = options.fetch(:root)
    @prefix = options.fetch(:ref_prefix)
    @candidate = %i[branch version commit].to_h { |key| [key.to_s, options.fetch(key)] }
    @releases = options.fetch(:releases)
    @reviews_path = options.fetch(:reviews)
    @approved_report = options[:approved_report]
    @report = {'schemaVersion' => 1, 'candidate' => @candidate, 'fixes' => [], 'historyErrors' => []}
  end

  def check
    snapshot = refs
    validate_inputs
    @reviews = ForwardPortAuditReviews.new(@reviews_path)
    entries = @lines.lines.values.sort_by { |entry| version_key(entry.fetch('line')) }
    entries.each do |entry|
      next if entry['state'] == 'development' || newer?(entry['line'], @line['line'])

      scan_line(entry)
    end
    raise Incomplete, 'Branch or tag refs changed during the audit. Refresh the source history and rerun.' unless refs == snapshot

    blocked = @report['fixes'].any? do |fix|
      fix['destinations'].any? { |destination| destination['status'] == 'blocked' }
    end
    @report['status'] = blocked || !@report['historyErrors'].empty? ? 'blocked' : 'pass'
    recheck_approval if @approved_report
    @report
  rescue Incomplete, ForwardPortAuditReviews::Invalid, ForwardPorts::Invalid, ReleaseLines::Invalid,
         JSON::ParserError, SystemCallError => error
    @report['status'] = 'incomplete'
    @report['historyErrors'] << {'reason' => error.message}
    @report
  end

  private

  def recheck_approval
    approved = JSON.parse(File.read(@approved_report), object_class: ForwardPorts::RecordFields)
    if !approved.is_a?(Hash) || approved['status'] != 'pass' || approved != @report
      @report['status'] = 'blocked'
      @report['historyErrors'] << {'reason' => 'Current candidate, release tags, source fixes or reviewed evidence differ from the approved audit. Review the current report before publication.'}
    end
  end

  def validate_inputs
    @branch, @version, @commit = @candidate.values_at('branch', 'version', 'commit')
    unless ReleaseLines::COMMIT === @commit && ReleaseLines::VERSION === @version
      raise Incomplete, 'Supply a full candidate commit and exact MAJOR.MINOR.PATCH version.'
    end
    if git('rev-parse', '--is-shallow-repository').strip != 'false'
      raise Incomplete, 'Complete source history is required. Fetch the missing history and tags.'
    end
    @inventory = JSON.parse(File.read(@releases))
    @lines = ReleaseLines::Snapshot.new(JSON.parse(git('show', "#{@prefix}/main:#{REGISTRY}")))
    @lines.lines.each_value do |entry|
      next unless entry['pendingBranchCreation']

      raise Incomplete, "Source history on #{entry['branch']} requires the verified branch bootstrap and registry update."
    end
    ReleaseLines::Validator.new(@lines, @inventory, root: @root, ref_prefix: @prefix).validate(nil, @branch)
    @line = @lines.lines.values.find { |entry| entry['branch'] == @branch }
    unless @line['targetVersion'] == @version && head(@branch) == @commit &&
           project_version(@commit, 'MARKETING_VERSION') == @version
      raise Incomplete, 'Candidate branch tip, reviewed target version and committed marketing version must match the exact candidate.'
    end
    @report['releaseTags'] = @inventory.reject { |release| release['isDraft'] }.map { |release| release.fetch('tagName') }
                                       .sort_by { |version| version_key(version) }.map do |version|
      tag = "refs/tags/#{version}"
      {'version' => version, 'tagObject' => git('rev-parse', '--verify', tag).strip,
       'commit' => git('rev-parse', '--verify', "#{tag}^{commit}").strip}
    end
    if refs.key?("refs/tags/#{@version}")
      raise Incomplete, "Candidate version #{@version} already has a tag."
    end
  end

  def scan_line(entry)
    branch = entry.fetch('branch')
    line = entry.fetch('line')
    previous = entry.fetch('startCommit')
    tip = head(branch)
    prefix = "#{ForwardPorts::Changes::PREFIX}#{line}/"
    if !git('ls-tree', '-r', '--name-only', '-z', previous, '--', prefix).empty?
      history_error(branch, previous, "Approved starting tree already contains #{prefix} records. Locate their original production fixes.")
    end
    commits = git('rev-list', '--first-parent', '--reverse', "#{previous}..#{tip}").lines.map(&:strip)
    if (commits.empty? && previous != tip) || (!commits.empty? && git('rev-parse', "#{commits.first}^1").strip != previous)
      raise Incomplete, "Incomplete first-parent source history on #{branch} from approved start #{previous}."
    end

    positions = ([previous] + commits).each_with_index.to_h
    publications = published_tags(line, positions)
    seen = {}
    commits.each do |commit|
      changes = ForwardPorts::Changes.new(method(:git), previous, commit)
      paths = changes.record_changes.select { |path, _| path.start_with?(prefix) }
      if paths.values.none? { |status| status == 'A' }
        production_paths = changes.production_paths
        unless production_paths.empty?
          history_error(branch, commit, "Production change has no added maintenance record for #{production_paths.join(', ')}.")
        end
      end
      paths.each do |path, status|
        if status != 'A' || seen.key?(path)
          history_error(branch, commit, "Preserve the original maintenance record #{path} from #{seen[path] || 'the approved starting tree'}.")
          next
        end
        seen[path] = commit
        released = publications.find { |_, position| position >= positions.fetch(commit) }
        scan_record(entry, commit, path, released && released.first)
      end
      previous = commit
    end
  end

  def published_tags(line, positions)
    versions = @inventory.select do |release|
      !release['isDraft'] && !release['isPrerelease'] && ReleaseLines.version_line(release['tagName']) == line
    end
    versions.map { |release| release.fetch('tagName') }.sort_by { |version| version_key(version) }.map do |version|
      commit = git('rev-parse', "--verify", "refs/tags/#{version}^{commit}").strip
      build = project_version(commit, 'CURRENT_PROJECT_VERSION')
      unless positions.key?(commit) && project_version(commit, 'MARKETING_VERSION') == version && ReleaseLines::BUILD === build
        raise Incomplete, "Verified stable tag #{version} must match its version/build on the line's first-parent source history."
      end
      [version, positions.fetch(commit)]
    end.tap do |tags|
      unless tags.each_cons(2).all? { |left, right| left.last < right.last }
        raise Incomplete, "Stable tags for #{line} are out of order on the source history."
      end
    end
  end

  def scan_record(entry, commit, path, published_version)
    record = ForwardPorts::Record.read(method(:git), commit, path, entry.fetch('line'))
    ports = record.fetch('forward_ports')
    versions = ports.map { |port| port.fetch('required_by') }
    lines = versions.map { |version| ReleaseLines.version_line(version) }
    unless lines.uniq == lines && !lines.empty? && versions.all? { |version| ReleaseLines::VERSION === version } &&
           versions.all? { |version| valid_deadline?(version, entry['line']) }
      raise ForwardPorts::Invalid, 'Use one exact target version per newer reviewed release line.'
    end
    source = {'line' => entry['line'], 'branch' => entry['branch'], 'issue' => record['issue'],
              'record' => path, 'commit' => commit, 'publishedIn' => published_version}
    inferred = missing_deadlines(ports, source)
    ports = add_amendments(ports, source)
    inferred.each do |version, reason|
      line = ReleaseLines.version_line(version)
      if ports.none? { |port| ReleaseLines.version_line(port.fetch('required_by')) == line }
        ports << {'required_by' => version, 'missing_amendment' => reason}
      end
    end
    destinations = ports.sort_by { |port| version_key(port.fetch('required_by')) }.map { |port| destination(source, port) }
    @report['fixes'] << {'source' => source, 'destinations' => destinations}
  rescue ForwardPorts::Invalid, JSON::ParserError => error
    history_error(entry['branch'], commit, "Invalid maintenance record #{path}. #{error.message}")
  end

  def add_amendments(ports, source)
    amended = ports.dup
    @reviews.amendments(source).each do |amendment|
      version = amendment.fetch('requiredBy')
      line = ReleaseLines.version_line(version)
      issue = amendment.fetch('issue')
      unless valid_deadline?(version, source['line']) &&
             amended.none? { |port| ReleaseLines.version_line(port.fetch('required_by')) == line } &&
             issue != source['issue'] && amended.none? { |port| port['issue'] == issue }
        raise ForwardPorts::Invalid, "Amendment #{version} must add a distinct issue on a new reviewed destination line."
      end
      amended << {'required_by' => version, 'issue' => issue, 'regression' => amendment.fetch('regression'),
                  'amendment' => amendment}
    end
    amended
  end

  def missing_deadlines(ports, source)
    last = ports.max_by { |port| version_key(port.fetch('required_by')) }
    last_line = ReleaseLines.version_line(last.fetch('required_by'))
    gaps = @lines.lines.keys.select { |line| newer?(line, source['line']) && newer?(last_line, line) }
    inferred = gaps.to_h do |line|
      [initial_target(line), 'Missing reviewed amendment for the intervening destination.']
    end
    next_deadline = cut_deadline(ports, source)
    if next_deadline
      inferred[next_deadline] ||= 'Missing reviewed amendment for the independent destination created at the cut.'
    end
    inferred
  end

  def cut_deadline(ports, source)
    first = ports.min_by { |port| version_key(port.fetch('required_by')) }
    first_line = ReleaseLines.version_line(first.fetch('required_by'))
    cut = @lines.lines.fetch(first_line)['startCommit']
    return unless cut

    next_line = @lines.lines.keys.sort_by { |line| version_key(line) }.find { |line| newer?(line, first_line) }
    return unless next_line

    # A separately published maintenance patch may have diverged from the cut.
    # Keep the independent check when the cut cannot prove it already contains that patch.
    published = source['publishedIn']
    if published
      release_commit = git('rev-parse', "--verify", "refs/tags/#{published}^{commit}").strip
      return if git('merge-base', cut, release_commit).strip == release_commit
    end

    initial_target(next_line)
  end

  def initial_target(line)
    stable = @inventory.reject { |release| release['isDraft'] || release['isPrerelease'] }
                       .map { |release| release.fetch('tagName') }
                       .select { |version| ReleaseLines.version_line(version) == line }
    stable.min_by { |version| version_key(version) } || @lines.lines.fetch(line).fetch('targetVersion')
  end

  def valid_deadline?(version, source_line)
    line = ReleaseLines.version_line(version)
    entry = @lines.lines[line]
    entry && newer?(line, source_line) && !newer?(version, entry['targetVersion'] || entry.fetch('publishedVersion'))
  end

  def destination(source, port)
    version = port.fetch('required_by')
    line = ReleaseLines.version_line(version)
    due = line == @line['line'] && !newer?(version, @version)
    result = {'requiredBy' => version, 'branch' => @lines.lines.fetch(line).fetch('branch'),
              'issue' => port['issue'], 'regression' => port['regression'], 'unaffected' => port['unaffected'],
              'recordEvidence' => port['evidence'], 'evidence' => nil, 'status' => 'pending',
              'reason' => 'Tracked independently for this destination.'}
    result['amendment'] = port['amendment'] if port['amendment']
    if port['missing_amendment']
      return result.merge('status' => due ? 'blocked' : 'pending', 'reason' => port['missing_amendment'])
    end
    return result unless due

    result['status'] = 'blocked'
    evidence = @reviews.proof(source, port, @candidate)
    if evidence
      result.merge('status' => evidence['kind'] == 'inapplicable' ? 'inapplicable' : 'satisfied',
                   'evidence' => evidence, 'reason' => nil)
    else
      result.merge('reason' => 'Missing candidate-specific result.')
    end
  rescue ForwardPortAuditReviews::Invalid => error
    result.merge('reason' => error.message)
  end

  def history_error(branch, commit, reason)
    @report['historyErrors'] << {'branch' => branch, 'commit' => commit, 'reason' => reason}
  end

  def version_key(version)
    ReleaseLines.version_key(version)
  end

  def newer?(left, right)
    (version_key(left) <=> version_key(right)).positive?
  end

  def project_version(commit, name)
    values = git('show', "#{commit}:Project.xcconfig").scan(/^\s*#{name}[ \t]*=[ \t]*(\S+)/).flatten
    values.first if values.one?
  end

  def head(branch)
    git('rev-parse', '--verify', "#{@prefix}/#{branch}^{commit}").strip
  end

  def refs
    git('for-each-ref', '--format=%(refname) %(objectname)', @prefix, 'refs/tags').lines.to_h { |line| line.split }
  end

  def git(*arguments)
    out, error, status = Open3.capture3('git', '--no-replace-objects', '-C', @root, *arguments)
    raise Incomplete, "Cannot read complete Git source history (#{arguments.first}). #{error.strip}" unless status.success?

    out
  end

  def self.run(argv)
    command = argv.shift
    options = {root: Dir.pwd, ref_prefix: 'refs/remotes/origin'}
    parser = OptionParser.new do |flags|
      flags.banner = 'Usage: ruby scripts/release/forward-port-audit.rb audit|recheck [options]'
      %w[root branch version commit releases reviews ref-prefix approved-report].each do |name|
        flags.on("--#{name} VALUE") { |value| options[name.tr('-', '_').to_sym] = value }
      end
      flags.on('-h', '--help') { puts flags; return 0 }
    end
    return (puts parser; 0) if %w[-h --help].include?(command)

    parser.parse!(argv)
    unless %w[audit recheck].include?(command) && argv.empty?
      raise OptionParser::InvalidArgument, parser.to_s
    end
    if (command == 'recheck') != options.key?(:approved_report)
      raise OptionParser::InvalidArgument, 'Supply --approved-report only with recheck.'
    end
    report = new(options).check
    puts JSON.pretty_generate(report)
    {'pass' => 0, 'blocked' => 1, 'incomplete' => 2}.fetch(report.fetch('status'))
  rescue KeyError, OptionParser::ParseError => error
    warn "Forward-port audit: #{error.message}"
    2
  end
end

exit ForwardPortAudit.run(ARGV) if $PROGRAM_NAME == __FILE__
