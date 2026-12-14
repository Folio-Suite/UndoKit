# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

module RepositorySettings
  class Controls
    FORK_PATH = 'actions/permissions/fork-pr-contributor-approval'.freeze
    APPROVAL_POLICIES = %w[first_time_contributors_new_to_github first_time_contributors all_external_contributors].freeze
    STAGES = %w[branch-rules fork-approvals immutable-releases].freeze
    RULESET_FIELDS = %w[name target enforcement bypass_actors conditions rules].freeze

    def initialize(api, settings)
      @api = api
      @settings = settings
      unless settings.fetch('forkApprovals') == { 'approval_policy' => 'all_external_contributors' } &&
             settings.fetch('immutableReleases') == { 'enabled' => true }
        raise Error, 'The settings file must retain the reviewed fork and immutable release policies.'
      end
    end

    def read(observed_org_policy: nil)
      local, inherited = rulesets
      desired = ruleset_value(@settings.fetch('branchRuleset'))
      matching = local.select { |rule| rule.fetch('name') == desired.fetch('name') }
      raise Error, 'Multiple repository rulesets use the managed name.' if matching.length > 1

      current = ruleset_details(matching.first, parents: false) if matching.first
      fork_policy = fork_approval(REPO_PATH)
      org_fork_policy, source = organization_policy(observed_org_policy)
      immutable = immutable_releases
      controls = {
        'branch-rules' => control('branch-rules', desired.fetch('name'), current && ruleset_value(current), desired,
                                  target_id: current && current.fetch('id')),
        'fork-approvals' => control('fork-approvals', 'approval_policy', { 'approval_policy' => fork_policy },
                                    @settings.fetch('forkApprovals')),
        'immutable-releases' => control('immutable-releases', 'enabled', immutable.slice('enabled'),
                                        @settings.fetch('immutableReleases'))
      }
      parent_controls = {
        'rulesets' => inherited.map do |entry|
          ruleset_details(entry, parents: true).slice('id', 'source', 'source_type', *RULESET_FIELDS)
        end,
        'forkApprovalPolicy' => org_fork_policy,
        'forkApprovalSource' => source,
        'immutableReleasesEnforcedByOwner' => immutable.fetch('enforced_by_owner')
      }
      [controls, parent_controls]
    end

    def write(change)
      value = change.fetch('new')
      case change.fetch('kind')
      when 'branch-rules'
        id = change.fetch('targetID')
        endpoint = "#{REPO_PATH}/rulesets"
        id ? @api.request('PUT', "#{endpoint}/#{id}", body: value) : @api.request('POST', endpoint, body: value)
      when 'fork-approvals'
        @api.request('PUT', "#{REPO_PATH}/#{FORK_PATH}", body: value)
      when 'immutable-releases'
        @api.request('PUT', "#{REPO_PATH}/immutable-releases")
      else
        raise Error, 'Unknown repository setting.'
      end
    end

    def branch_blockers(change)
      old = change.fetch('old')
      return [] unless old

      desired = change.fetch('new')
      new_rules = desired.fetch('rules').to_h { |rule| [rule.fetch('type'), rule] }
      removes_rules = old.fetch('rules').any? do |rule|
        new_rule = new_rules[rule.fetch('type')]
        next true unless new_rule

        previous = rule.fetch('parameters', {})
        replacement = new_rule.fetch('parameters', {})
        next true unless (previous.keys - replacement.keys).empty?

        old_checks = previous.fetch('required_status_checks', [])
        new_checks = replacement.fetch('required_status_checks', [])
        !(old_checks - new_checks).empty?
      end
      old_refs = old.dig('conditions', 'ref_name', 'include') || []
      new_refs = desired.dig('conditions', 'ref_name', 'include')
      if old.fetch('target') != 'branch' || removes_rules || !(old_refs - new_refs).empty? ||
         !(old.fetch('conditions').keys - desired.fetch('conditions').keys).empty?
        return ['The managed ruleset contains unmanaged controls. Review them independently before replacing it.']
      end

      []
    end

    private

    def organization_policy(observed)
      policy = fork_approval('orgs/Folio-Suite')
      raise Error, 'Organization page and API disagree.' if observed && observed != policy

      [policy, 'api']
    rescue APIError => error
      raise unless error.http == '403' && APPROVAL_POLICIES.include?(observed)

      [observed, 'organization-page']
    end

    def control(kind, key, old, value, target_id: nil)
      { 'kind' => kind, 'key' => key, 'targetID' => target_id, 'old' => old, 'new' => value }
    end

    def rulesets
      endpoint = "#{REPO_PATH}/rulesets"
      local = @api.list("#{endpoint}?includes_parents=false&per_page=100").sort_by { |rule| ruleset_id(rule) }
      all = @api.list("#{endpoint}?includes_parents=true&per_page=100").sort_by { |rule| ruleset_id(rule) }
      local_visible = all.select { |rule| repository_ruleset?(rule) }
      unless local.all? { |rule| repository_ruleset?(rule) } && local == local_visible &&
             all.map { |rule| rule.fetch('id') }.uniq.size == all.size
        raise Error, 'Cannot verify local and inherited rulesets. Retry with a fresh preview.'
      end

      inherited = all - local_visible
      unless inherited.all? { |rule| %w[Organization Enterprise].include?(rule.fetch('source_type')) }
        raise Error, 'Cannot verify the source of an inherited ruleset.'
      end

      [local, inherited]
    end

    def repository_ruleset?(entry)
      entry.fetch('source_type') == 'Repository' && entry.fetch('source').casecmp?(REPOSITORY)
    end

    def ruleset_id(rule)
      id = rule.fetch('id')
      raise Error, 'Cannot verify ruleset ID.' unless id.is_a?(Integer) && id.positive?

      id
    end

    def ruleset_details(entry, parents:)
      rule = @api.read("#{REPO_PATH}/rulesets/#{ruleset_id(entry)}?includes_parents=#{parents}")
      fields = %w[id name source source_type enforcement]
      unless rule.slice(*fields) == entry.slice(*fields) && rule.key?('conditions') && rule.fetch('rules').is_a?(Array)
        raise Error, 'Cannot verify ruleset details. Retry with a fresh preview.'
      end

      rule
    end

    def ruleset_value(rule)
      value = RULESET_FIELDS.to_h { |field| [field, rule.fetch(field)] }
      raise Error, 'Cannot verify ruleset bypass actors.' unless value.fetch('bypass_actors').is_a?(Array)

      refs = value.dig('conditions', 'ref_name')
      refs.transform_values!(&:sort) if refs && refs.values.all? { |entry| entry.is_a?(Array) }
      value['rules'] = value.fetch('rules').map do |entry|
        normalized = entry.dup
        parameters = normalized['parameters']&.dup
        if parameters
          # GitHub may include defaults for optional fields omitted in the request.
          parameters.delete('allowed_merge_methods') if Array(parameters['allowed_merge_methods']).sort == %w[merge rebase squash]
          parameters.delete('required_reviewers') if parameters['required_reviewers'] == []
          extra = 'require_extra_approval_for_unattributed_changes'
          if entry['type'] == 'pull_request' &&
             (parameters[extra] == false || (parameters[extra] == true && parameters['required_approving_review_count'] == 0))
            parameters.delete(extra)
          end
          parameters.delete('dismissal_restriction') if parameters['dismissal_restriction'] == { 'enabled' => false, 'allowed_actors' => [] }
          parameters.delete('do_not_enforce_on_create') if parameters['do_not_enforce_on_create'] == false
          normalized['parameters'] = parameters
        end
        normalized.delete('parameters') if parameters == {} || parameters.nil?
        normalized
      end.sort_by { |entry| entry.fetch('type') }
      value
    end

    def fork_approval(scope)
      policy = @api.read("#{scope}/#{FORK_PATH}").fetch('approval_policy')
      raise Error, "Cannot verify fork contributor approval at #{scope}." unless APPROVAL_POLICIES.include?(policy)

      policy
    end

    def immutable_releases
      value = @api.read("#{REPO_PATH}/immutable-releases")
      unless [true, false].include?(value.fetch('enabled')) &&
             (value.fetch('enforced_by_owner') == false || (value['enabled'] && value['enforced_by_owner'] == true))
        raise Error, 'Cannot verify immutable release policy.'
      end

      value
    rescue APIError => error
      raise unless error.http == '404'

      # This endpoint uses 404 for disabled. The caller already verified repository
      # admin access and successfully read the repository Administration policy.
      { 'enabled' => false, 'enforced_by_owner' => false }
    end
  end
end
