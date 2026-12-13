#!/usr/bin/env ruby
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'json'
require 'open3'
require 'optparse'

module ReleaseLines
  class Invalid < StandardError; end

  VERSION = /\A(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\z/
  LINE = /\A(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\z/
  COMMIT = /\A[0-9a-f]{40}\z/
  BUILD = /\A[1-9]\d*\z/
  STATES = %w[supported qualifying development inactive].freeze

  def self.version_key(version)
    version.split('.').map(&:to_i)
  end

  def self.version_line(version)
    version.rpartition('.').first
  end

  class Snapshot
    attr_reader :lines, :supported, :qualifying, :development

    def initialize(data)
      unless data.is_a?(Hash) && data['schemaVersion'] == 1 && data['lines'].is_a?(Array)
        raise Invalid, 'Use a release-lines object with schemaVersion 1 and a lines array.'
      end

      @lines = {}
      data['lines'].each do |entry|
        validate_entry(entry)
        line = entry['line']
        raise Invalid, "Duplicate line #{line}. Keep one reviewed record per release line." if @lines.key?(line)

        @lines[line] = entry
      end

      @supported = unique_state('supported', required: true)
      @development = unique_state('development', required: true)
      @qualifying = unique_state('qualifying', required: false)
      ordered = [@supported, @qualifying, @development].compact.map { |entry| ReleaseLines.version_key(entry['line']) }
      unless ordered == ordered.sort
        raise Invalid, 'Order the development and qualifying lines after the supported line.'
      end
    end

    private

    def unique_state(state, required:)
      matches = @lines.values.select { |entry| entry['state'] == state }
      if matches.length > 1 || (required && matches.empty?)
        raise Invalid, "Ambiguous #{state} line. Keep #{required ? 'exactly' : 'at most'} one reviewed #{state} line."
      end

      matches.first
    end

    def validate_entry(entry)
      unless entry.is_a?(Hash) && LINE === entry['line'] && STATES.include?(entry['state'])
        raise Invalid, 'Give each release line a MAJOR.MINOR identity and a recognized state.'
      end

      line = entry['line']
      state = entry['state']
      expected_branch = state == 'development' ? 'main' : "maintenance/#{line}"
      unless entry['branch'] == expected_branch
        raise Invalid, "Set #{line} to branch #{expected_branch} while it is #{state}."
      end
      if state != 'development' && !(COMMIT === entry['startCommit'])
        raise Invalid, "Record the full approved starting commit for #{expected_branch}."
      end
      if entry.key?('pendingBranchCreation') && (state != 'supported' || entry['pendingBranchCreation'] != true)
        raise Invalid, "Use pendingBranchCreation only for the initial supported branch bootstrap."
      end

      target = entry['targetVersion']
      approval = entry['exceptionalBackportApproval']
      if state == 'inactive' && (target || approval)
        unless target && approval.is_a?(String) && !approval.strip.empty?
          raise Invalid, "Obtain maintainer approval for #{expected_branch} and record the exact patch target and approval reference."
        end
      elsif approval
        raise Invalid, "Reserve exceptional backport approval for an inactive line."
      end
      if target || state != 'inactive'
        validate_version(line, target, 'targetVersion')
      end
      if %w[supported inactive].include?(state)
        published = entry['publishedVersion']
        validate_version(line, published, 'publishedVersion')
        unless BUILD === entry['publishedBuild']
          raise Invalid, "Record #{published}'s positive published build number as a string."
        end
        if target && (ReleaseLines.version_key(target) <=> ReleaseLines.version_key(published)) != 1
          raise Invalid, "Choose an unpublished patch version newer than #{published} for #{expected_branch}."
        end
      elsif entry.key?('publishedVersion') || entry.key?('publishedBuild')
        raise Invalid, "Record stable publication for #{line} only after stable publication is verified."
      end
    end

    def validate_version(line, version, field)
      return if VERSION === version && ReleaseLines.version_line(version) == line

      raise Invalid, "Set #{line}'s #{field} to an exact MAJOR.MINOR.PATCH version on that line."
    end
  end

  class Validator
    def initialize(snapshot, releases, root:, ref_prefix:)
      @snapshot = snapshot
      @root = root
      @ref_prefix = ref_prefix
      @releases = releases
    end

    def validate(previous, target_branch)
      validate_publications
      validate_branches(previous)
      validate_transition(previous) if previous
      validate_target_branch(target_branch) if target_branch
      {
        'supported' => @snapshot.supported['line'],
        'qualifying' => @snapshot.qualifying && @snapshot.qualifying['line'],
        'development' => @snapshot.development['line'],
        'lines' => @snapshot.lines.values
      }
    end

    private

    def validate_publications
      unless @releases.is_a?(Array) && @releases.all? { |release| release_record?(release) }
        raise Invalid, 'Refresh the GitHub release inventory with all four documented fields.'
      end

      published = @releases.reject { |release| release['isDraft'] }
      stable = published.reject { |release| release['isPrerelease'] }
      tags = published.map { |release| release['tagName'] }
      unless tags.uniq == tags
        raise Invalid, 'Resolve duplicate releases in the GitHub inventory and collect it again.'
      end
      tags.each do |version|
        unless git('cat-file', '-t', "refs/tags/#{version}") == 'tag'
          raise Invalid, "Fetch and verify annotated tag #{version} for the published GitHub release."
        end
      end

      latest = stable.max_by { |release| ReleaseLines.version_key(release['tagName']) }
      marked_latest = published.select { |release| release['isLatest'] }
      unless latest && latest['tagName'] == @snapshot.supported['publishedVersion'] && marked_latest == [latest]
        raise Invalid, 'Verify the published stable release and the GitHub Latest selection before changing routine support.'
      end

      stable.each do |release|
        version = release['tagName']
        line = ReleaseLines.version_line(version)
        next if @snapshot.lines.key?(line)

        raise Invalid, "Record the published stable line #{line} in release-lines.json."
      end
      @snapshot.lines.each_value do |entry|
        version = entry['publishedVersion']
        newest = stable.select { |release| ReleaseLines.version_line(release['tagName']) == entry['line'] }
                       .max_by { |release| ReleaseLines.version_key(release['tagName']) }
        next if !version && !newest

        unless version && newest && newest['tagName'] == version
          raise Invalid, "Refresh the reviewed stable publication record for #{entry['line']} from GitHub and its tag."
        end
        validate_tag(entry)
      end
    end

    def release_record?(release)
      release.is_a?(Hash) && VERSION === release['tagName'] &&
        %w[isDraft isPrerelease isLatest].all? { |key| [true, false].include?(release[key]) }
    end

    def validate_tag(entry)
      version = entry['publishedVersion']
      config = git('show', "refs/tags/#{version}^{commit}:Project.xcconfig")
      unless config && config.scan(/^\s*MARKETING_VERSION[ \t]*=[ \t]*(\S+)/).flatten == [version] &&
             config.scan(/^\s*CURRENT_PROJECT_VERSION[ \t]*=[ \t]*(\S+)/).flatten == [entry['publishedBuild']]
        raise Invalid, "Fetch and verify annotated tag #{version} and reconcile its version and build with the review."
      end
    end

    def validate_branches(previous)
      @snapshot.lines.each_value do |entry|
        branch = entry['branch']
        head = git('rev-parse', '--verify', "#{@ref_prefix}/#{branch}^{commit}")
        start = entry['startCommit']
        if entry['pendingBranchCreation']
          published_commit = git('rev-parse', '--verify', "refs/tags/#{entry['publishedVersion']}^{commit}")
          unless start == published_commit
            raise Invalid, "Reconcile the pending #{branch} start with the approved published tag."
          end
          next unless head
        end
        raise Invalid, "Refresh #{@ref_prefix}/#{branch} before validation." unless head
        next unless start

        prior = previous && previous.lines[entry['line']]
        new_branch = entry['pendingBranchCreation'] || (prior && (prior['branch'] != branch || prior['pendingBranchCreation']))
        if new_branch && start != head
          raise Invalid, "Branch #{branch} points at the wrong starting commit. Stop and verify the approved cut at #{start}."
        end
        if new_branch && entry['state'] == 'qualifying' && !git('merge-base', '--is-ancestor', start, "#{@ref_prefix}/main")
          raise Invalid, "Choose and verify the qualification commit on main before cutting #{branch}."
        end
        unless git('merge-base', '--is-ancestor', start, head)
          raise Invalid, "Branch #{branch} is missing approved starting commit #{start}. Stop and inspect its history."
        end

        version = entry['publishedVersion']
        next unless version

        tag = "refs/tags/#{version}^{commit}"
        unless git('merge-base', '--is-ancestor', start, tag) && git('merge-base', '--is-ancestor', tag, head)
          raise Invalid, "Reconcile #{branch} and the verified publication #{version} with the approved starting commit."
        end
      end
    end

    def validate_transition(previous)
      prior_qualification = previous.qualifying
      if prior_qualification && previous.supported['line'] == @snapshot.supported['line']
        target = prior_qualification['targetVersion']
        unless @snapshot.qualifying && @snapshot.qualifying['targetVersion'] == target
          raise Invalid, "Keep qualifying version #{target} on its branch until its stable publication."
        end
      end

      previous.lines.each do |line, prior|
        current = @snapshot.lines[line]
        if prior['startCommit'] && prior['startCommit'] != current&.fetch('startCommit', nil)
          raise Invalid, "Preserve the reviewed starting commit on #{prior['branch']} and inspect the recorded lineage."
        end
        next unless prior['state'] == 'inactive'

        unless current && current['state'] == 'inactive'
          raise Invalid, "Keep older line #{line} inactive and use an approved exceptional backport."
        end
        next if prior['publishedVersion'] == current['publishedVersion']

        unless prior['exceptionalBackportApproval'] && prior['targetVersion'] == current['publishedVersion'] &&
               !current['exceptionalBackportApproval']
          raise Invalid, "Restore the reviewed approval for the published #{line} backport, then retire it in the new record."
        end
      end

      prior_development = previous.development
      if prior_development['line'] != @snapshot.development['line']
        cut = @snapshot.qualifying
        unless cut && cut['line'] == prior_development['line'] && cut['targetVersion'] == prior_development['targetVersion']
          raise Invalid, 'Carry the earlier main target into qualification before advancing main.'
        end
      end

      return if previous.supported['line'] == @snapshot.supported['line']

      unless previous.qualifying && previous.qualifying['targetVersion'] == @snapshot.supported['publishedVersion'] &&
             @snapshot.lines.dig(previous.supported['line'], 'state') == 'inactive'
        raise Invalid, 'Verify the published stable release from qualification, then retire routine support for the old line.'
      end
    end

    def validate_target_branch(branch)
      entry = @snapshot.lines.values.find { |line| line['branch'] == branch }
      raise Invalid, "Choose a target branch from the reviewed release lines." unless entry
      if entry['pendingBranchCreation']
        raise Invalid, "Complete the protected branch bootstrap for #{branch} before targeting it."
      end
      return if entry['state'] != 'inactive' || entry['exceptionalBackportApproval']

      raise Invalid, "Obtain maintainer approval for an exact exceptional patch before changing inactive branch #{branch}."
    end

    def git(*arguments)
      output, _error, status = Open3.capture3('git', '-C', @root, *arguments)
      output.strip if status.success?
    end
  end

  def self.run(arguments)
    options = { root: Dir.pwd, ref_prefix: 'refs/remotes/origin' }
    parser = OptionParser.new do |definition|
      definition.banner = 'Usage: ruby scripts/maintenance/release-lines.rb --releases PATH [options]'
      definition.on('--releases PATH', 'Fresh GitHub release inventory JSON') { |path| options[:releases] = path }
      definition.on('--metadata PATH', 'Reviewed current release-lines JSON') { |path| options[:metadata] = path }
      definition.on('--previous PATH', 'Reviewed previous release-lines JSON for a transition check') { |path| options[:previous] = path }
      definition.on('--target-branch NAME', 'Check whether a proposed change may target a branch') { |name| options[:target_branch] = name }
      definition.on('--root PATH', 'Git repository containing the release tags and refs') { |path| options[:root] = path }
      definition.on('--ref-prefix REF', 'Branch ref namespace (default refs/remotes/origin)') { |ref| options[:ref_prefix] = ref }
    end
    parser.parse!(arguments)
    unless arguments.empty? && options[:releases]
      raise Invalid, "Supply --releases PATH and only documented options.\n#{parser}"
    end

    metadata = options[:metadata] || File.join(options[:root], '.github/repository/release-lines.json')
    current = Snapshot.new(JSON.parse(File.read(metadata)))
    previous = Snapshot.new(JSON.parse(File.read(options[:previous]))) if options[:previous]
    releases = JSON.parse(File.read(options[:releases]))
    validator = Validator.new(current, releases, root: options[:root], ref_prefix: options[:ref_prefix])
    puts JSON.pretty_generate(validator.validate(previous, options[:target_branch]))
    0
  rescue Invalid, JSON::ParserError, OptionParser::ParseError, SystemCallError => error
    warn "Release lines: #{error.message}"
    1
  end
end

exit ReleaseLines.run(ARGV) if $PROGRAM_NAME == __FILE__
