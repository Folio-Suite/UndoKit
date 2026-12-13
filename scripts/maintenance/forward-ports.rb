#!/usr/bin/env ruby
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require_relative 'release-lines'

class ForwardPorts
  class Invalid < StandardError; end
  class Incomplete < StandardError; end

  class RecordFields < Hash
    def []=(key, value)
      raise Invalid, 'Duplicate field in maintenance record' if key?(key)

      super
    end
  end

  def initialize(options)
    @candidate = options['candidate']
    @root = options.fetch('root')
    @base = options.fetch('base')
    @head = options.fetch('head')
    @branch = options.fetch('branch')
    @lines = ReleaseLines::Snapshot.new(JSON.parse(File.read(options.fetch('lines'))))
  end

  def check
    raise Invalid, 'Supply full commit IDs' unless [@base, @head].all? { |sha| ReleaseLines::COMMIT === sha }
    @source = @lines.lines.values.find { |entry| entry['branch'] == @branch && @branch != 'main' }
    raise Invalid, 'Use a known maintenance branch' unless @source

    if @source['state'] == 'inactive' && !@source['exceptionalBackportApproval']
      raise Invalid, 'Obtain exceptional backport approval on main before targeting this inactive line'
    end
    puts "Checking #{@branch} for #{@source.fetch('targetVersion')}"
    paths = git('diff', '--no-renames', '--name-only', '-z', @base, @head, '--').split("\0")
    records, changes = paths.partition { |path| path.start_with?('.github/maintenance/') }
    if records.empty?
      return 'No production change' if changes.all? { |path| tooling?(path) }

      raise Invalid, 'Add a production record under .github/maintenance/'
    end
    raise Invalid, 'Complete maintenance branch setup before production fixes' if @source['pendingBranchCreation']

    additions = git('diff', '--diff-filter=A', '--no-renames', '--name-only', '-z', @base, @head, '--').split("\0")
    raise Invalid, 'Preserve previous production records' unless (records - additions).empty?

    records.map { |path| record(path) }
  end

  private

  def version_bump?
    old, current = [@base, @head].map do |revision|
      git('show', "#{revision}:Project.xcconfig").lines.map do |line|
        line.sub(/\AMARKETING_VERSION = \d+\.\d+\.\d+$/, 'MARKETING_VERSION')
            .sub(/\ACURRENT_PROJECT_VERSION = \d+$/, 'CURRENT_PROJECT_VERSION')
      end
    end
    old == current
  end

  def record(path)
    unless git('ls-tree', @head, '--', path).start_with?('100644 blob ')
      raise Invalid, 'Use a regular JSON record'
    end

    data = JSON.parse(git('show', "#{@head}:#{path}"), object_class: RecordFields)
    fields(data, %w[issue line forward_ports])
    unless data['line'] == @source['line'] && path == ".github/maintenance/#{@source['line']}/#{data['issue']}.json"
      raise Invalid, 'Use the production line and issue as the record key'
    end
    private_fix = data['issue'].is_a?(String)
    source = private_fix ? opaque(data['issue']) : issue(data['issue'])
    ports = data.fetch('forward_ports')
    unless ports.is_a?(Array) && ports.all? { |port| port.is_a?(Hash) && port['required_by'].is_a?(String) } &&
           valid_destinations?(ports.map { |port| port['required_by'] })
      raise Invalid, "Track exactly one destination per version: #{deadlines.join(', ')}"
    end
    references = [source] + ports.map { |port| port['issue'] }.compact
    raise Invalid, 'Use distinct issues per destination' unless references == references.uniq

    if private_fix
      ports.each do |port|
        fields(port, %w[required_by issue regression])
        opaque(port['issue'])
        opaque(port['regression'])
      end
      return 'Tracked private fix. Verify references in the private review.'
    end

    targets = ports.map do |port|
      if port.key?('unaffected')
        fields(port, %w[required_by unaffected evidence])
        text(port, 'unaffected')
        text(port, 'evidence')
        "#{port['required_by']} unaffected"
      else
        fields(port, %w[required_by issue regression])
        text(port, 'regression')
        "#{port['required_by']} #{issue(port['issue'])}"
      end
    end
    "#{source} -> #{targets.join(', ')}"
  end

  def opaque(reference)
    raise Invalid, 'Use only opaque private references' unless /\ASEC-[0-9a-f]{16}\z/ === reference

    reference
  end

  def fields(object, keys)
    return if object.is_a?(Hash) && object.keys.sort == keys.sort

    raise Invalid, "Expected fields #{keys.join(', ')}"
  end

  def text(object, key)
    value = object[key]
    raise Invalid, "Supply #{key}" unless value.is_a?(String) && !value.strip.empty?
  end

  def valid_destinations?(versions)
    return versions.sort == deadlines.sort unless @candidate

    # Recheck committed obligations without imposing later branch cuts on old records.
    return false unless versions.all? { |version| ReleaseLines::VERSION === version }

    lines = versions.map { |version| ReleaseLines.version_line(version) }
    source = ReleaseLines.version_key(@source['line'])
    !lines.empty? && lines.uniq == lines && lines.all? do |line|
      @lines.lines.key?(line) && (ReleaseLines.version_key(line) <=> source).positive?
    end
  end

  def deadlines
    source = ReleaseLines.version_key(@source['line'])
    @lines.lines.values.select do |entry|
      entry['state'] != 'inactive' && (ReleaseLines.version_key(entry['line']) <=> source).positive?
    end.map { |entry| entry.fetch('targetVersion') }
  end

  def issue(number)
    raise Invalid, 'Use a positive UndoKit issue number' unless number.is_a?(Integer) && number.positive?

    out, status = Open3.capture2('gh', 'api', "repos/Folio-Suite/UndoKit/issues/#{number}")
    raise Incomplete, "Unable to verify issue ##{number}" unless status.success?

    info = JSON.parse(out)
    unless info.is_a?(Hash) && info['number'] == number && !info.key?('pull_request') &&
           info['repository_url'] == 'https://api.github.com/repos/Folio-Suite/UndoKit'
      raise Invalid, "Verify ##{number} is an UndoKit issue, not a pull request or transfer"
    end

    number
  rescue JSON::ParserError
    raise Incomplete, "Unreadable issue response for ##{number}"
  end

  def tooling?(path)
    return version_bump? if path == 'Project.xcconfig'
    return true if path.start_with?('UndoKit/UndoKit.docc/') && path.end_with?('.md', '.svg')

    path.start_with?('scripts/', 'docs/', '.github/', 'UndoKitTests/',
                     'UndoKitPersistenceTests/', 'Examples/') || path.match?(/\A[^\/]+\.md\z/)
  end

  def git(*args)
    out, status = Open3.capture2('git', '-C', @root, *args)
    raise Incomplete, 'Cannot read the requested Git history' unless status.success?

    out
  end
end

begin
  options = {}
  parser = OptionParser.new do |cli|
    cli.on('--candidate', 'Recheck a previously merged candidate using its recorded deadlines') { options['candidate'] = true }
    %w[root base head branch lines].each do |name|
      cli.on("--#{name} VALUE") { |value| options[name] = value }
    end
  end
  parser.parse!
  raise OptionParser::InvalidArgument unless ARGV.empty?

  puts ForwardPorts.new(options).check
rescue ForwardPorts::Incomplete, SystemCallError => error
  warn "Incomplete forward-port check: #{error.message}"
  exit 2
rescue JSON::ParserError
  abort 'Invalid JSON in forward-port inputs'
rescue ForwardPorts::Invalid, ReleaseLines::Invalid, OptionParser::ParseError, KeyError => error
  abort "Invalid forward-port inputs: #{error.message}"
end
