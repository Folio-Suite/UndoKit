# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require_relative 'qualification-policy'
require_relative 'qualification-scale'

class QualificationEvidence
  class Invalid < StandardError; end

  IDENTITY_FIELDS = %w[branch sourceCommit candidateID manifestSHA256 archiveSHA256].freeze
  TOOLCHAIN_FIELDS = {
    'xcodeVersion' => /\A\d+(?:\.\d+){0,2}\z/, 'xcodeBuild' => /\A\d{2}[A-Z]\d{1,5}[a-z]?\z/,
    'swiftVersion' => /\A\d+(?:\.\d+){0,2}\z/
  }.freeze
  ENVIRONMENT_FIELDS = {
    'platform' => /\A(?:macOS|iOS|iPadOS)\z/, 'osVersion' => /\A\d+(?:\.\d+){0,2}\z/,
    'osBuild' => /\A\d{2}[A-Z]\d{1,5}[a-z]?\z/, 'execution' => /\A(?:host|hardware|vm|simulator)\z/,
    'architecture' => /\A(?:arm64|x86_64)\z/
  }.freeze
  AUTHORITY = %r{\Ahttps://github\.com/Folio-Suite/UndoKit/issues/[1-9]\d*(?:\#issuecomment-[1-9]\d*)?\z}.freeze
  PHYSICAL_LIMITATIONS = {
    'no-unresolved-physical-question' => 'The maintainer concluded that this candidate has no unresolved behavior that requires physical hardware.',
    'file-protection' => 'The physical file-protection question was removed from this candidate’s required scope.',
    'input-interaction' => 'The physical input interaction question was removed from this candidate’s required scope.',
    'interruption' => 'The physical interruption question was removed from this candidate’s required scope.'
  }.freeze
  EXECUTION_REQUIREMENTS = {
    'physical-behavior' => [%w[macOS iOS iPadOS], %w[hardware]],
    'mobile-interruption' => [%w[iOS iPadOS], %w[hardware simulator]],
    'scale-ios' => [%w[iOS iPadOS], %w[hardware simulator]],
    'scale-mac' => [%w[macOS], %w[host hardware vm]]
  }.freeze
  ADVISORY_FIELDS = %w[groups submissionP95Seconds reopenP95Seconds peakResidentBytes peakOwnedAllocatedBytes].freeze

  def initialize(candidate:, checks:, targets:, private_directory:, reviewed_waiver:)
    @candidate = candidate
    @checks = checks.to_h { |check| [check.fetch('check'), check] }
    @targets = targets
    @private = private_directory
    @reviewed_waiver = reviewed_waiver
  end

  def collect(packet_path, local_receipts)
    manual = packet_path ? read_packet(packet_path) : []
    (local_receipts + manual).each do |receipt|
      check = @checks[receipt.fetch('check')]
      raise Invalid, 'receipt references a check outside the selected qualification profile' unless check && check['classification'] != 'policy'

      @checks[check.fetch('check')] = assess(check, receipt)
    end
    @checks.values
  end

  # A frozen public report omits private receipts, but must still describe
  # the method, environment and scope of every asserted result.
  def self.verify_report!(report)
    targets = report.fetch('currentRuntimes')
    {'macOS' => 14, 'iOS' => 17, 'iPadOS' => 17}.each do |platform, floor|
      version = targets.fetch(platform)
      raise Invalid, 'invalid current runtime' unless ENVIRONMENT_FIELDS['osVersion'] === version && version.to_i > floor
    end
    rules = QualificationPolicy.checks(report.fetch('profile')).to_h { |rule| [rule.fetch('check'), rule] }
    report.fetch('checks').each do |check|
      name = check.fetch('check')
      rule = rules.fetch(name)
      if rule['classification'] == 'policy'
        raise Invalid, 'invalid policy limitation' unless rule == check
        next
      end
      if check['status'] == 'waived'
        unless name == 'physical-behavior' && PHYSICAL_LIMITATIONS.value?(check['limitation']) &&
               AUTHORITY === check['authority'] && check['required'] == false
          raise Invalid, 'invalid waiver scope or authority'
        end
        next
      end
      fields = %w[classification kind route configuration required]
      raise Invalid, 'qualification method differs from policy' unless check.slice(*fields) == rule.slice(*fields)
      next unless rule['required'] || check['status'] == 'advisory'

      environment = metadata(check['environment'], ENVIRONMENT_FIELDS)
      unless environment && applicable_runtime?(name, environment, targets) &&
             check['toolchain'] == report.dig('candidate', 'toolchain')
        raise Invalid, 'missing or inconsistent runtime evidence'
      end
    end
  end

  private

  def read_packet(path)
    path = File.realpath(path)
    @packet_directory = File.dirname(path)
    bytes = File.binread(path)
    packet = JSON.parse(bytes)
    unless packet.is_a?(Hash) && packet['schemaVersion'] == 1 && packet['candidate'] == @candidate.slice(*IDENTITY_FIELDS)
      raise Invalid, 'manual evidence packet must bind the exact source, candidate, manifest and archive'
    end
    receipts = packet['checks']
    raise Invalid, 'manual evidence checks must be an array of receipts' unless receipts.is_a?(Array) && receipts.all? { |item| item.is_a?(Hash) }

    names = receipts.map { |receipt| receipt['check'] }
    raise Invalid, 'manual evidence names the same check more than once' unless names.uniq == names
    if names.any? { |name| !@checks.key?(name) || @checks.fetch(name)['classification'] != 'manual' }
      raise Invalid, 'manual packets may supply only manual checks in the selected qualification profile'
    end

    File.binwrite(File.join(@private, 'manual-evidence.json'), bytes)
    UndoKitCandidate.write_json(File.join(@private, 'manual-origin.json'), {'path' => path})
    receipts
  end

  def assess(check, receipt)
    status = receipt['status']
    return waive(check, receipt) if status == 'waived'
    allowed = check.fetch('kind') == 'advisory' ? %w[advisory missing failed] : %w[passed missing failed]
    return failed(check, 'invalid-result') unless allowed.include?(status)

    toolchain = self.class.metadata(receipt['toolchain'], TOOLCHAIN_FIELDS)
    environment = self.class.metadata(receipt['environment'], ENVIRONMENT_FIELDS)
    check = check.merge('toolchain' => toolchain, 'environment' => environment).compact
    return check.merge('status' => status) if status == 'missing' || status == 'failed'
    unless receipt.values_at('kind', 'route', 'configuration') == check.values_at('kind', 'route', 'configuration')
      return failed(check, 'wrong-method-route-or-configuration')
    end

    return failed(check, 'missing-or-invalid-toolchain-and-environment') unless toolchain && environment
    return failed(check, 'toolchain-differs-from-candidate') unless toolchain == @candidate.fetch('toolchain')
    return failed(check, 'wrong-runtime') unless self.class.applicable_runtime?(check.fetch('check'), environment, @targets)

    if check.fetch('classification') == 'manual'
      artifact = artifact_path(receipt['artifact'])
      return failed(check, 'missing-or-changed-retained-evidence') unless artifact && observation_recorded?(receipt)
      if check.fetch('kind') == 'scale' && !scale_complete?(check.fetch('check'), receipt, artifact)
        return failed(check, 'scale-evidence-incomplete')
      end
    end

    if status == 'advisory'
      measured = measurements(receipt['measurements'])
      return failed(check, 'missing-advisory-measurements') if measured.empty?

      check = check.merge('measurements' => measured)
    end
    check.merge('status' => status)
  end

  def self.metadata(raw, schema)
    return unless raw.is_a?(Hash)

    selected = raw.slice(*schema.keys)
    selected if schema.all? { |field, pattern| selected[field].is_a?(String) && pattern.match?(selected[field]) }
  end

  def measurements(raw)
    return {} unless raw.is_a?(Hash)

    raw.slice(*ADVISORY_FIELDS).select { |_, value| value.is_a?(Numeric) && value.finite? && value >= 0 }
  end

  def self.applicable_runtime?(name, environment, targets)
    platform, execution = environment.values_at('platform', 'execution')
    requirements = EXECUTION_REQUIREMENTS[name]
    return requirements[0].include?(platform) && requirements[1].include?(execution) if requirements

    expected = QualificationPolicy::OS_GATES[name]
    return true unless expected

    expected_platform, floor = expected
    version = environment.fetch('osVersion')
    return false unless platform == expected_platform
    return false unless (platform == 'macOS' ? %w[host hardware vm] : %w[hardware simulator]).include?(execution)
    return version.split('.').first.to_i == floor if floor

    version == targets[platform]
  end

  def artifact_path(reference)
    return unless reference.is_a?(Hash)

    path, sha = reference.values_at('path', 'sha256')
    return unless path.is_a?(String) && !path.empty? && !path.start_with?('/') && !path.split('/').include?('..')

    real = File.realpath(File.join(@packet_directory, path))
    real if real.start_with?(@packet_directory + '/') && File.file?(real) && Digest::SHA256.file(real).hexdigest == sha
  rescue SystemCallError
    nil
  end

  def observation_recorded?(receipt)
    observation = receipt['observation']
    observation.is_a?(String) && !observation.strip.empty?
  end

  def waive(check, receipt)
    limitation = PHYSICAL_LIMITATIONS[receipt['limitation']]
    authority = receipt['authority']
    if check.fetch('check') == 'physical-behavior' && limitation && authority.is_a?(String) && AUTHORITY.match?(authority) &&
       observation_recorded?(receipt) && reviewed_decision?(receipt)
      return check.merge('status' => 'waived', 'required' => false, 'limitation' => limitation, 'authority' => authority)
    end

    failed(check, 'no-applicable-waiver-authority')
  end

  def reviewed_decision?(receipt)
    reference = receipt['artifact']
    return false unless @reviewed_waiver && reference.is_a?(Hash) && reference['sha256'] == @reviewed_waiver

    path = artifact_path(reference)
    return false unless path

    bytes = File.binread(path)
    return false unless Digest::SHA256.hexdigest(bytes) == @reviewed_waiver

    decision = JSON.parse(bytes)
    expected = {'schemaVersion' => 1, 'candidate' => @candidate.slice(*IDENTITY_FIELDS), 'decision' => 'accepted',
                'authority' => receipt.fetch('authority'), 'limitation' => receipt.fetch('limitation')}
    return false unless decision.is_a?(Hash) && decision.reject { |key, _| %w[maintainer rationale].include?(key) } == expected
    return false unless decision.values_at('maintainer', 'rationale').all? { |value| value.is_a?(String) && !value.strip.empty? }

    File.binwrite(File.join(@private, 'physical-waiver.json'), bytes)
    true
  rescue JSON::ParserError, SystemCallError
    false
  end

  def scale_complete?(name, receipt, artifact)
    report = UndoKitCandidate.json(artifact)
    if name == 'scale-mac'
      QualificationScale.mac_complete?(report, @candidate, receipt)
    else
      build = artifact_path(receipt['buildManifest'])
      build && QualificationScale.ios_complete?(report, UndoKitCandidate.json(build), Digest::SHA256.file(build).hexdigest, @candidate, receipt)
    end
  rescue JSON::ParserError, KeyError, NoMethodError, TypeError
    false
  end

  def failed(check, reason)
    check.merge('status' => 'failed', 'reason' => reason)
  end
end
