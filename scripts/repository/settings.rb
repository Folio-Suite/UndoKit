# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'digest'
require 'json'
require 'open3'
require 'optparse'
require 'uri'
require_relative '../maintenance/milestone-plan'
require_relative '../maintenance/release-lines'
require_relative 'activation-evidence'
require_relative 'controls'

module RepositorySettings
  REPOSITORY = 'Folio-Suite/UndoKit'.freeze
  REPO_PATH = "repos/#{REPOSITORY}".freeze

  class Error < StandardError; end

  class APIError < Error
    attr_reader :http

    def initialize(method, endpoint, http)
      @http = http
      super("GitHub #{method} #{endpoint} failed#{" (HTTP #{http})" if http}")
    end
  end

  class GitHub
    def read(endpoint)
      request('GET', endpoint)
    end

    def list(endpoint, field: nil)
      pages = request('GET', endpoint, paginate: true)
      pages = pages.map { |page| page.fetch(field) } if field && pages.is_a?(Array)
      unless pages.is_a?(Array) && !pages.empty? && pages.all? { |page| page.is_a?(Array) }
        raise Error, "Cannot verify paginated response from #{endpoint}"
      end

      pages.flatten(1)
    end

    def request(method, endpoint, paginate: false, body: nil)
      arguments = ['gh', 'api', '--hostname', 'github.com', '--method', method,
                   '-H', 'Accept: application/vnd.github+json', '-H', 'X-GitHub-Api-Version: 2026-03-10', endpoint]
      arguments.concat(%w[--paginate --slurp]) if paginate
      arguments.concat(%w[--input -]) if body
      environment = { 'GH_PROMPT_DISABLED' => '1', 'GH_DEBUG' => nil }
      stdout, stderr, status = Open3.capture3(environment, *arguments, stdin_data: body ? JSON.generate(body) : '')
      unless status.success?
        http = stderr[/\(HTTP (\d{3})\)/, 1]
        raise APIError.new(method, endpoint, http)
      end

      return if stdout.strip.empty? && method != 'GET'

      JSON.parse(stdout)
    rescue JSON::ParserError
      raise Error, "GitHub returned invalid JSON for #{method} #{endpoint}"
    rescue Errno::ENOENT
      raise Error, 'Install and authenticate the GitHub CLI before running repository settings.'
    end
  end

  class Plan
    def initialize(checkout, api, selection, observed_org_policy: nil)
      @checkout = checkout
      @observed_org_policy = observed_org_policy
      @api = api
      @selection = selection
      sources = %w[scripts/repository/settings.rb scripts/repository/controls.rb scripts/repository/activation-evidence.rb
                   scripts/maintenance/milestone-plan.rb scripts/maintenance/release-lines.rb]
      sources << 'scripts/release/qualification-policy.rb' if selection['draftReadiness']
      @inputs = sources.to_h do |path|
        [path, Digest::SHA256.file(File.expand_path("../../#{path}", __dir__)).hexdigest]
      end
    end

    def preview
      repository = @api.read(REPO_PATH)
      unless repository.fetch('full_name') == REPOSITORY && repository.fetch('id').is_a?(Integer)
        raise Error, "GitHub did not verify repository #{REPOSITORY}"
      end

      unless repository.dig('permissions', 'admin') == true
        raise Error, "Cannot verify repository administration permissions for #{REPOSITORY}"
      end

      @controls = Controls.new(@api, config('settings'))
      controls, inherited = @controls.read(observed_org_policy: @observed_org_policy)
      intake = label_changes + milestone_changes
      activation = @selection.fetch('activation')
      change = controls.fetch(activation) if activation
      changes = activation ? [change].reject { |entry| entry['old'] == entry['new'] } : intake
      evidence, blockers = activation_prerequisites(change, repository.fetch('id')) unless changes.empty?
      {
        'schemaVersion' => 1,
        'repository' => { 'name' => REPOSITORY, 'id' => repository.fetch('id') },
        'selection' => @selection,
        'changes' => changes,
        'blockers' => blockers || [],
        'prerequisites' => evidence || [],
        'controls' => controls,
        'inherited' => inherited,
        'inputSHA256' => @inputs.dup
      }
    end

    def apply(reviewed)
      current = preview
      raise Error, 'The reviewed preview is stale. Review a fresh preview before applying settings.' unless reviewed == current
      unless current.fetch('blockers').empty?
        raise Error, "Prerequisites block apply: #{current.fetch('blockers').join(' ')}"
      end

      begin
        current.fetch('changes').each { |change| write(change) }
        result = preview
        unless result.fetch('repository') == current.fetch('repository') && result.fetch('changes').empty?
          raise Error, 'Readback found drift in the managed settings.'
        end

        result
      rescue Error, ArgumentError, KeyError, TypeError => error
        raise Error, "#{error.message}\nApply stopped. Review a fresh preview to verify completed changes and resume."
      end
    end

    private

    def activation_prerequisites(change, repository_id)
      return [[], []] unless change

      verifier = ActivationEvidence.new(@api, repository_id)
      if change.fetch('kind') == 'immutable-releases'
        return verifier.immutable_releases(@selection.fetch('draftReadiness'))
      end
      return [[], []] unless change.fetch('kind') == 'branch-rules'

      snapshot = ReleaseLines::Snapshot.new(config('release-lines'))
      branches = snapshot.lines.values.select { |line| line.fetch('state') != 'inactive' || line['targetVersion'] }
                         .map { |line| line.fetch('branch') }.sort_by { |branch| [branch == 'main' ? 0 : 1, branch] }
      rule = change.fetch('new').fetch('rules').find { |entry| entry.fetch('type') == 'required_status_checks' }
      check = rule.fetch('parameters').fetch('required_status_checks').first
      evidence, blockers = verifier.branch_rules(@selection.fetch('ciRunIDs'), branches, check)
      [evidence, blockers + @controls.branch_blockers(change)]
    end

    def config(name)
      relative_path = ".github/repository/#{name}.json"
      bytes = File.binread(File.join(@checkout, relative_path))
      @inputs[relative_path] = Digest::SHA256.hexdigest(bytes)
      result = JSON.parse(bytes)
      raise Error, "Use schema 1 in #{relative_path}" unless result.fetch('schemaVersion') == 1

      result
    end

    def label_changes
      current = @api.list("#{REPO_PATH}/labels?per_page=100")
      desired = config('labels').fetch('labels')
      manage('label', 'name', %w[name color description], desired, current, case_insensitive: true)
    end

    def milestone_changes
      current = @api.list("#{REPO_PATH}/milestones?state=all&per_page=100")
      unless current.all? { |entry| %w[open closed].include?(entry.fetch('state')) }
        raise Error, 'Cannot verify milestone state.'
      end

      desired = MilestonePlan.open_targets(config('milestones'), current)
      manage('milestone', 'title', %w[title description state], desired, current)
    end

    def manage(kind, key_field, fields, desired, current, case_insensitive: false)
      key = lambda do |entry|
        value = entry.fetch(key_field)
        raise Error, "Cannot verify #{kind} name." unless value.is_a?(String) && !value.empty?

        case_insensitive ? value.downcase : value
      end
      indexed = current.group_by(&key)
      wanted = desired.group_by(&key)
      if indexed.values.any? { |items| items.size > 1 } || wanted.values.any? { |items| items.size > 1 }
        raise Error, "Cannot verify duplicate #{kind} names"
      end

      wanted.sort.map do |name, entries|
        prior = indexed.fetch(name, []).first
        old = fields.to_h { |field| [field, prior.fetch(field)] } if prior
        new_value = fields.to_h { |field| [field, entries.first.fetch(field)] }
        comparison = old
        if kind == 'label'
          new_value['color'] = hex_color(new_value.fetch('color'))
          comparison = old.merge('color' => hex_color(old.fetch('color'))) if old
        end
        next if comparison == new_value

        target = prior.fetch(kind == 'milestone' ? 'number' : 'id') if prior
        if prior && (!target.is_a?(Integer) || !target.positive?)
          raise Error, "Cannot verify #{kind} identifier for #{name}."
        end

        { 'kind' => kind, 'key' => name, 'targetID' => target, 'old' => old, 'new' => new_value }
      end.compact
    end

    def hex_color(value)
      unless value.is_a?(String) && /\A[0-9a-f]{6}\z/i.match?(value)
        raise Error, 'Cannot verify label color.'
      end

      value.downcase
    end

    def write(change)
      old = change.fetch('old')
      value = change.fetch('new')
      case change.fetch('kind')
      when 'label'
        endpoint = "#{REPO_PATH}/labels"
        return @api.request('POST', endpoint, body: value) unless old

        label = URI.encode_www_form_component(old.fetch('name')).gsub('+', '%20')
        body = value.reject { |key| key == 'name' }.merge('new_name' => value.fetch('name'))
        @api.request('PATCH', "#{endpoint}/#{label}", body: body)
      when 'milestone'
        endpoint = "#{REPO_PATH}/milestones"
        return @api.request('POST', endpoint, body: value) unless old

        @api.request('PATCH', "#{endpoint}/#{change.fetch('targetID')}", body: value)
      else
        @controls.write(change)
      end
    end
  end

  def self.checkout
    root, _, status = Open3.capture3('git', 'rev-parse', '--show-toplevel')
    raise Error, 'Run from a trusted UndoKit Git checkout.' unless status.success?

    root = root.strip
    origin, _, status = Open3.capture3('git', 'remote', 'get-url', 'origin', chdir: root)
    acceptable = %w[https://github.com/ git@github.com: ssh://git@github.com/].flat_map do |prefix|
      ["#{prefix}#{REPOSITORY}", "#{prefix}#{REPOSITORY}.git"]
    end
    unless status.success? && acceptable.any? { |url| url.casecmp?(origin.strip) }
      raise Error, "Expected GitHub repository #{REPOSITORY} as origin"
    end

    root
  end

  def self.run(arguments)
    command = arguments.shift
    reviewed_path = nil
    activation = nil
    ci_run_ids = []
    draft_readiness = nil
    observed_org_policy = nil
    parser = OptionParser.new do |options|
      options.banner = 'Usage: settings.rb check|preview [--activate SETTING] or settings.rb apply --plan FILE'
      options.on('--plan FILE', 'The JSON saved from a reviewed preview') { |file| reviewed_path = file }
      options.on('--observed-org-policy POLICY', 'Fork policy just read on the signed-in Folio-Suite Actions page') do |policy|
        raise Error, 'Unknown organization fork policy.' unless Controls::APPROVAL_POLICIES.include?(policy)

        observed_org_policy = policy
      end
      options.on('--activate SETTING', Controls::STAGES, 'Preview or check an independent setting') { |value| activation = value }
      options.on('--ci-run ID', Integer, 'Successful Actions run for a target branch, repeatable') { |id| ci_run_ids << id }
      options.on('--draft-readiness FILE', 'Verified five-asset draft rehearsal') { |file| draft_readiness = File.expand_path(file) }
    end
    parser.parse!(arguments)
    unless %w[check preview apply].include?(command) && arguments.empty? &&
           (command == 'apply' ? reviewed_path && activation.nil? : reviewed_path.nil?) &&
           (ci_run_ids.empty? || activation == 'branch-rules') && (draft_readiness.nil? || activation == 'immutable-releases')
      raise Error, parser.banner
    end
    raise Error, 'Run repository settings locally, outside GitHub Actions.' if ENV.key?('GITHUB_ACTIONS')

    reviewed = JSON.parse(File.read(reviewed_path)) if reviewed_path
    raise Error, 'Use a reviewed repository settings preview.' if reviewed_path && !reviewed.is_a?(Hash)

    selection = reviewed ? reviewed.fetch('selection') : {
      'activation' => activation, 'ciRunIDs' => ci_run_ids.uniq.sort, 'draftReadiness' => draft_readiness
    }
    plan = Plan.new(checkout, GitHub.new, selection, observed_org_policy: observed_org_policy)
    result = reviewed ? plan.apply(reviewed) : plan.preview
    puts JSON.pretty_generate(result)
    return 0 unless command == 'check'
    return 2 unless result.fetch('blockers').empty?

    result.fetch('changes').empty? ? 0 : 1
  rescue Error, ReleaseLines::Invalid, OptionParser::ParseError, JSON::ParserError, ArgumentError, KeyError, TypeError, Errno::ENOENT => error
    warn error.message
    2
  end
end

exit RepositorySettings.run(ARGV)
