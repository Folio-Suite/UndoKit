# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'digest'

class ForwardPortAuditReviews
  class Invalid < StandardError; end

  SOURCE_FIELDS = %w[sourceLine sourceIssue sourceCommit requiredBy].freeze
  REVIEW_FIELDS = %w[submittedBy reviewedBy review].freeze
  OBLIGATION_FIELDS = (SOURCE_FIELDS + %w[regression case]).freeze
  RESULT_FIELDS = (OBLIGATION_FIELDS + REVIEW_FIELDS + %w[candidateVersion kind mapping evidence]).freeze
  AMENDMENT_FIELDS = (SOURCE_FIELDS + REVIEW_FIELDS + %w[issue regression reason]).freeze
  SHA256 = /\A[0-9a-f]{64}\z/

  def initialize(path)
    @directory = File.dirname(File.realpath(path))
    data = json(File.read(path))
    fields(data, %w[schemaVersion amendments results])
    unless data['schemaVersion'] == 1 && data['amendments'].is_a?(Array) && data['results'].is_a?(Array)
      raise Invalid, 'Use schemaVersion 1 and amendments and results arrays in the review packet.'
    end

    @amendments = {}
    data['amendments'].each do |record|
      validate_record(record, AMENDMENT_FIELDS)
      validate_issue(record['issue'], record['sourceIssue'].is_a?(String))
      if record['sourceIssue'].is_a?(String) && !ForwardPorts::Record.opaque?(record['regression'])
        raise Invalid, 'Use an opaque regression reference in a private amendment.'
      end
      text(record, 'regression', 'reason')
      index(@amendments, record, SOURCE_FIELDS)
    end
    @results = {}
    data['results'].each do |record|
      validate_record(record, RESULT_FIELDS)
      unless ReleaseLines::VERSION === record['candidateVersion']
        raise Invalid, 'Use an exact candidate version in the reviewed result.'
      end
      index(@results, record, SOURCE_FIELDS + ['candidateVersion'])
    end
  end

  def amendments(source)
    @amendments.values.select { |entry| entry.values_at(*SOURCE_FIELDS.take(3)) == source_key(source) }
  end

  def proof(source, port, candidate)
    key = source_key(source) + [port.fetch('required_by'), candidate.fetch('version')]
    result = @results[key]
    return unless result

    text(result, 'regression', 'case', 'mapping')
    unless result['regression'] == (port['regression'] || port['unaffected'])
      raise Invalid, 'Review must map the test or exception to the recorded regression.'
    end
    unless %w[test manual inapplicable].include?(result['kind'])
      raise Invalid, 'Use a reviewed test, manual result or explanation of inapplicability.'
    end
    if port['unaffected'] && result['kind'] != 'inapplicable'
      raise Invalid, 'Provide an independently reviewed explanation for the recorded inapplicability.'
    end
    reference = result['evidence']
    receipt = read_receipt(reference)
    unless receipt['schemaVersion'] == 1 && receipt['candidate'] == candidate
      raise Invalid, 'Evidence receipt must identify the exact candidate branch, version and commit.'
    end
    unless receipt['obligation'] == result.slice(*OBLIGATION_FIELDS)
      raise Invalid, 'Evidence receipt must identify the reviewed regression, case and destination obligation.'
    end
    expected_status = result['kind'] == 'inapplicable' ? 'inapplicable' : 'passed'
    unless receipt['status'] == expected_status
      raise Invalid, "Evidence status is #{receipt['status'].inspect}. This #{result['kind']} result requires #{expected_status}."
    end
    text(receipt, 'observation', 'artifact')
    result.slice(*REVIEW_FIELDS, 'kind', 'case', 'mapping').merge(reference).merge(receipt.slice('observation', 'artifact'))
  rescue SystemCallError, JSON::ParserError, ForwardPorts::Invalid => error
    raise Invalid, "Cannot verify the retained evidence receipt. #{error.message}"
  end

  private

  def json(text)
    JSON.parse(text, object_class: ForwardPorts::RecordFields)
  end

  def index(index, record, fields)
    key = record.values_at(*fields)
    raise Invalid, "Duplicate reviewed entry for #{key.join(' / ')}." if index.key?(key)

    index[key] = record
  end

  def validate_record(record, keys)
    fields(record, keys)
    line, issue, commit, required = record.values_at(*SOURCE_FIELDS)
    validate_issue(issue, issue.is_a?(String))
    unless ReleaseLines::LINE === line && ReleaseLines::COMMIT === commit && ReleaseLines::VERSION === required
      raise Invalid, 'Identify the reviewed source fix and exact destination version.'
    end
    text(record, *REVIEW_FIELDS)
    if record['submittedBy'].strip.casecmp?(record['reviewedBy'].strip)
      raise Invalid, 'Use an independent reviewer for the forwarded regression or amendment.'
    end
  end

  def validate_issue(issue, private_fix)
    if private_fix ? ForwardPorts::Record.opaque?(issue) : ForwardPorts::Record.valid_issue?(issue)
      return
    end

    raise Invalid, 'Use a positive UndoKit issue or the corresponding private opaque reference.'
  end

  def source_key(source)
    source.values_at('line', 'issue', 'commit')
  end

  def fields(record, keys)
    unless record.is_a?(Hash) && record.keys.sort == keys.sort
      raise Invalid, "Expected reviewed fields #{keys.join(', ')}."
    end
  end

  def text(record, *keys)
    keys.each do |key|
      value = record[key]
      raise Invalid, "Supply #{key} in the reviewed evidence." unless value.is_a?(String) && !value.strip.empty?
    end
  end

  def read_receipt(reference)
    fields(reference, %w[path sha256])
    name = reference['path']
    unless name.is_a?(String) && !name.empty? && !name.start_with?('/') &&
           name.split('/').none? { |component| %w[. ..].include?(component) } &&
           !name.include?("\0") && SHA256 === reference['sha256']
      raise Invalid, 'Use a relative retained evidence path and its SHA-256.'
    end
    path = File.realpath(File.join(@directory, name))
    unless path.start_with?("#{@directory}/") && File.file?(path)
      raise Invalid, 'Evidence receipt must be a regular file inside the review packet directory.'
    end
    bytes = File.binread(path)
    unless Digest::SHA256.hexdigest(bytes) == reference['sha256']
      raise Invalid, 'Evidence receipt SHA-256 differs from the reviewed digest.'
    end
    receipt = json(bytes)
    fields(receipt, %w[schemaVersion candidate obligation status observation artifact])
    receipt
  end
end
