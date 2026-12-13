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

  class Changes
    PREFIX = '.github/maintenance/'.freeze

    attr_reader :record_changes

    def initialize(git, base, head)
      @git, @base, @head = git, base, head
      @other_paths = []
      @record_changes = {}
      git.call('diff', '--no-renames', '--name-status', '-z', base, head, '--').split("\0").each_slice(2) do |status, path|
        if path.start_with?(PREFIX)
          @record_changes[path] = status
        else
          @other_paths << path
        end
      end
    end

    def production_paths
      @other_paths.reject { |path| tooling?(path) }
    end

    private

    def version_bump?
      old, current = [@base, @head].map do |revision|
        @git.call('show', "#{revision}:Project.xcconfig").lines.map do |line|
          line.sub(/\AMARKETING_VERSION = \d+\.\d+\.\d+$/, 'MARKETING_VERSION')
              .sub(/\ACURRENT_PROJECT_VERSION = \d+$/, 'CURRENT_PROJECT_VERSION')
        end
      end
      old == current
    end

    def tooling?(path)
      return version_bump? if path == 'Project.xcconfig'
      return true if path.start_with?('UndoKit/UndoKit.docc/') && path.end_with?('.md', '.svg')

      path.start_with?('scripts/', 'docs/', '.github/', 'UndoKitTests/',
                       'UndoKitPersistenceTests/', 'Examples/') || path.match?(/\A[^\/]+\.md\z/)
    end
  end

  class Record
    def self.valid_issue?(number)
      number.is_a?(Integer) && number.positive?
    end

    def self.opaque?(reference)
      /\ASEC-[0-9a-f]{16}\z/ === reference
    end

    def self.read(git, head, path, line)
      unless git.call('ls-tree', head, '--', path).start_with?('100644 blob ')
        raise Invalid, 'Use a regular JSON record'
      end

      data = JSON.parse(git.call('show', "#{head}:#{path}"), object_class: RecordFields)
      fields(data, %w[issue line forward_ports])
      unless data['line'] == line && path == "#{Changes::PREFIX}#{line}/#{data['issue']}.json"
        raise Invalid, 'Use the production line and issue as the record key'
      end

      source = data['issue']
      private_fix = source.is_a?(String)
      validate_issue(source, private_fix)
      ports = data.fetch('forward_ports')
      unless ports.is_a?(Array) && ports.all? { |port| port.is_a?(Hash) && port['required_by'].is_a?(String) }
        raise Invalid, 'Track exactly one destination per version'
      end

      references = [source] + ports.map { |port| port['issue'] }.compact
      raise Invalid, 'Use distinct issues per destination' unless references == references.uniq

      ports.each do |port|
        if !private_fix && port.key?('unaffected')
          fields(port, %w[required_by unaffected evidence])
          text(port, 'unaffected')
          text(port, 'evidence')
        else
          fields(port, %w[required_by issue regression])
          validate_issue(port['issue'], private_fix)
          if private_fix
            validate_issue(port['regression'], true)
          else
            text(port, 'regression')
          end
        end
      end
      data
    end

    def self.validate_issue(value, private_fix)
      if private_fix
        raise Invalid, 'Use only opaque private references' unless opaque?(value)
      elsif !valid_issue?(value)
        raise Invalid, 'Use a positive UndoKit issue number'
      end
    end

    def self.fields(object, keys)
      return if object.is_a?(Hash) && object.keys.sort == keys.sort

      raise Invalid, "Expected fields #{keys.join(', ')}"
    end

    def self.text(object, *keys)
      keys.each do |key|
        value = object[key]
        raise Invalid, "Supply #{key}" unless value.is_a?(String) && !value.strip.empty?
      end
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
    changes = Changes.new(method(:git), @base, @head)
    records = changes.record_changes
    if records.empty?
      return 'No production change' if changes.production_paths.empty?

      raise Invalid, 'Add a production record under .github/maintenance/'
    end
    raise Invalid, 'Complete maintenance branch setup before production fixes' if @source['pendingBranchCreation']

    raise Invalid, 'Preserve previous production records' unless records.values.all? { |status| status == 'A' }

    records.keys.map { |path| record(path) }
  end

  private

  def record(path)
    data = Record.read(method(:git), @head, path, @source['line'])
    ports = data.fetch('forward_ports')
    unless valid_destinations?(ports.map { |port| port['required_by'] })
      raise Invalid, "Track exactly one destination per version: #{deadlines.join(', ')}"
    end
    return 'Tracked private fix. Verify references in the private review.' if data['issue'].is_a?(String)

    source = issue(data['issue'])
    targets = ports.map do |port|
      if port.key?('unaffected')
        "#{port['required_by']} unaffected"
      else
        "#{port['required_by']} #{issue(port['issue'])}"
      end
    end
    "#{source} -> #{targets.join(', ')}"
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
    raise Invalid, 'Use a positive UndoKit issue number' unless Record.valid_issue?(number)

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

  def git(*args)
    out, status = Open3.capture2('git', '-C', @root, *args)
    raise Incomplete, 'Cannot read the requested Git history' unless status.success?

    out
  end
end

if $PROGRAM_NAME == __FILE__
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
end
