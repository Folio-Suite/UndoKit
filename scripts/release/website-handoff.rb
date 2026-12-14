#!/usr/bin/env ruby
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'digest'
require 'json'
require 'open3'
require 'optparse'
require 'time'
require_relative 'assets'

module WebsiteHandoff
  class Error < StandardError; end

  SITE = 'https://foliosuite.dev'.freeze
  RELEASE = 'https://github.com/Folio-Suite/UndoKit/releases'.freeze
  WORKFLOW = 'https://github.com/Folio-Suite/www-folio/actions/workflows/documentation-asset.yml'.freeze
  VERSION = /\A(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\z/
  COMMIT = /\A[0-9a-f]{40}\z/
  SHA256 = /\A[0-9a-f]{64}\z/
  LANDING = 'documentation/undokit/'.freeze
  GUIDE = 'documentation/undokit/installingundokit/'.freeze
  SYMBOL = 'documentation/undokit/historysession/'.freeze
  TOPICS = [LANDING, GUIDE, SYMBOL].freeze

  def self.numbered_base(version)
    "/UndoKit/versions/#{version}/"
  end

  def self.matches?(pattern, value)
    value.is_a?(String) && pattern.match?(value)
  end

  def self.read_evidence(path, digest, label)
    raise Error, "supply #{label} and its independently retained SHA-256" unless path && SHA256.match?(digest)

    bytes = File.binread(path)
    raise Error, "#{label} SHA-256 mismatch" unless Digest::SHA256.hexdigest(bytes) == digest

    evidence = JSON.parse(bytes)
    raise Error, "invalid #{label} JSON object" unless evidence.is_a?(Hash)

    evidence
  rescue SystemCallError, JSON::ParserError
    raise Error, "cannot read #{label} as JSON"
  end

  def self.get(path, origin: SITE)
    output, _, status = Open3.capture3('curl', '--disable', '--fail', '--silent', '--show-error',
                                      '--proto', '=https', '--max-time', '15', '--max-filesize', '16777216',
                                      '--write-out', '%{http_code}', origin + path, binmode: true)
    unless status.success? && output.byteslice(-3, 3) == '200' && output.bytesize > 3
      raise Error, "public request failed for #{path}"
    end

    output.byteslice(0...-3)
  rescue Errno::ENOENT
    raise Error, 'curl is required for website verification'
  end

  def self.object(bytes, label)
    value = JSON.parse(bytes)
    raise Error, "invalid metadata for #{label}" unless value.is_a?(Hash)

    value
  rescue JSON::ParserError
    raise Error, "invalid JSON for #{label}"
  end

  def self.docc_asset(path)
    bytes = get(path)
    if bytes.match?(/\A\s*<(?:!doctype\s+html|html)\b/i)
      raise Error, "#{path} served an HTML page in place of a DocC asset"
    end

    bytes
  end

  def self.deployed_version(registry, version, commit = nil)
    matching = registry.fetch('versions').select { |entry| entry['version'] == version }
    entry = matching.first
    unless matching.length == 1 && entry['basePath'] == numbered_base(version) &&
           matches?(COMMIT, entry['sourceCommit']) && (!commit || entry['sourceCommit'] == commit) &&
           entry['routes'].is_a?(Array) && (TOPICS - entry['routes']).empty?
      raise Error, "deployment registry does not bind version #{version} to the expected source and sampled routes"
    end
  end

  def self.verify_docc(base)
    # GitHub Pages must serve the DocC shell even when a guide or symbol is opened directly.
    render_assets = TOPICS.flat_map do |route|
      html = get(base + route)
      assets = html.scan(/(?:src|href)=["'](#{Regexp.escape(base)}(?:js|css)\/[a-zA-Z0-9_.-]+)["']/).flatten
      unless html.include?(%(<div id="app">)) && html.match?(/var baseUrl\s*=\s*["']#{Regexp.escape(base)}["']/) &&
             assets.any? { |asset| asset.end_with?('.js') } && assets.any? { |asset| asset.end_with?('.css') }
        raise Error, "invalid DocC refresh shell for #{base + route}"
      end
      assets
    end
    render_assets.uniq.each { |asset| docc_asset(asset) }

    topic_paths = TOPICS.map { |route| "data/#{route.chomp('/')}.json" }
    topic_bytes = topic_paths.map { |path| get(base + path) }
    landing, guide, symbol = TOPICS.zip(topic_bytes).map { |route, bytes| object(bytes, base + route) }
    linked = landing.fetch('topicSections').flat_map { |section| section.fetch('identifiers') }
    references = landing.fetch('references').values_at(*linked).compact
    { GUIDE => 'article', SYMBOL => 'symbol' }.each do |route, kind|
      unless references.any? { |reference| reference['kind'] == kind && reference['url'] == "/#{route.chomp('/')}" }
        raise Error, "DocC landing page is missing the linked #{kind} #{base + route}"
      end
    end
    guidance = JSON.generate(guide.fetch('primaryContentSections'))
    unless guide.dig('metadata', 'title') == 'Installing UndoKit' && guidance.match?(/source package|swift package/i) &&
           guidance.include?('XCFramework') && symbol.dig('metadata', 'title') == 'HistorySession' &&
           symbol.dig('metadata', 'symbolKind').is_a?(String)
      raise Error, "missing installation guidance or symbol content at #{base}"
    end

    search_bytes = get(base + 'index/index.json')
    entries = object(search_bytes, base + 'index/index.json').fetch('interfaceLanguages').fetch('swift').dup
    paths = []
    until entries.empty?
      entry = entries.pop
      paths << entry['path']
      entries.concat(entry.fetch('children', []))
    end
    unless TOPICS.all? { |route| paths.include?("/#{route.chomp('/')}") }
      raise Error, "DocC search index is missing sampled topics at #{base}"
    end

    navigator = docc_asset(base + 'index/navigator.index')
    files = topic_paths + %w[index/index.json index/navigator.index]
    files.zip(topic_bytes + [search_bytes, navigator]).to_h.transform_values { |bytes| Digest::SHA256.hexdigest(bytes) }
  rescue TypeError, KeyError, NoMethodError
    raise Error, "invalid DocC topic or search metadata at #{base}"
  end

  def self.deployment_registry
    registry = object(get('/_documentation/undokit/publication.json'), 'deployment registry')
    unless registry['schemaVersion'] == 1 && matches?(VERSION, registry['latest']) &&
           registry['versions'].is_a?(Array) && registry['versions'].all? { |entry| entry.is_a?(Hash) }
      raise Error, 'invalid deployment registry'
    end

    registry
  end

  def self.check_website(report, name)
    result = yield
    report.fetch('websiteChecks')[name] = 'passed'
    result
  rescue Error => error
    report.fetch('websiteErrors')[name] = error.message
    nil
  end

  def self.previous_latest(options)
    return unless options[:previous_verification] || options[:previous_verification_sha256]

    previous = read_evidence(options[:previous_verification], options[:previous_verification_sha256],
                             'previous website verification')
    latest = previous['lastVerifiedDocumentationVersion']
    unless previous['schemaVersion'] == 1 && previous['websiteVerification'] == 'passed' &&
           matches?(VERSION, latest) && previous['observedWebsiteLatest'] == latest &&
           previous['intendedWebsiteLatest'] == latest
      raise Error, 'previous website verification must be a successful verification receipt'
    end

    latest
  end

  def self.verify(report, options)
    version = report.fetch('version')
    latest = report.fetch('intendedWebsiteLatest')
    report['lastVerifiedDocumentationVersion'] = previous_latest(options)
    report['websiteChecks'] = { 'registry' => 'pending', 'numbered' => 'pending', 'latest' => 'pending', 'githubLatest' => 'pending' }
    report['websiteErrors'] = {}
    registry = check_website(report, 'registry') { deployment_registry }
    return unless registry

    report['observedWebsiteLatest'] = registry.fetch('latest')
    released_digests = check_website(report, 'numbered') do
      deployed_version(registry, version, report.fetch('sourceCommit'))
      digests = verify_docc(numbered_base(version))
      unless digests == report['documentationSamples']
        raise Error, 'numbered documentation samples differ from the released archive'
      end
      digests
    end
    check_website(report, 'latest') do
      raise Error, "website Latest does not match GitHub Latest #{latest}" unless registry['latest'] == latest

      latest_digests = released_digests
      if latest != version
        deployed_version(registry, latest)
        latest_digests = verify_docc(numbered_base(latest))
      end
      raise Error, 'Latest cannot be verified while its numbered documentation is pending' unless latest_digests
      raise Error, "website Latest content differs from numbered documentation #{latest}" unless verify_docc('/') == latest_digests

      report['lastVerifiedDocumentationVersion'] = latest
    end
    check_website(report, 'githubLatest') do
      data = object(get('/repos/Folio-Suite/UndoKit/releases/latest', origin: 'https://api.github.com'), 'GitHub Latest')
      observed = data['tag_name']
      unless matches?(VERSION, observed) && data['draft'] == false && data['prerelease'] == false &&
             data['html_url'] == "#{RELEASE}/tag/#{observed}"
        raise Error, 'invalid GitHub Latest release'
      end
      report['observedGitHubLatest'] = observed
      raise Error, "GitHub Latest is now #{observed}. Review the handoff again." unless observed == latest
    end
    report['websiteVerification'] = 'passed' if report.fetch('websiteErrors').empty?
  end

  def self.complete_verification(report)
    version = report.fetch('version')
    qualification = "#{RELEASE}/download/#{version}/UndoKit-#{version}-qualification.json"
    rows = report.fetch('assets').sort.map { |name, sha| "| `#{name}` | `#{sha}` |" }.join("\n")
    body = <<~MARKDOWN
      [UndoKit #{version}](#{report.fetch('releaseURL')}) shipped from `#{report.fetch('sourceCommit')}`.
      The public source and binary installation checks passed. See the [qualification report](#{qualification}) for the release's coverage and limits.

      Public HTTP checks passed for [version #{version}](#{report.fetch('numberedURL')}) and [Latest](#{report.fetch('latestURL')}).
      GitHub Latest and website Latest were both `#{report.fetch('observedWebsiteLatest')}`.

      | Published asset | SHA-256 |
      | --- | --- |
      #{rows}
    MARKDOWN
    report['auditEntry'] = { 'body' => body, 'sha256' => Digest::SHA256.hexdigest(body) }
    report['closureChecklist'] = [
      'Record the published version, approved source, installation result and website verification with the release evidence.',
      'Check the installation guide, search, symbol navigation and direct refresh in a browser on the numbered and Latest routes.',
      'Review the proposed public audit body and obtain separate authorization for the exact text and destination before posting.',
      'Close only bugs confirmed shipped in this version with their regression evidence and release link.',
      'Keep unfinished forward-ports open with their affected release lines and deadlines.',
      'Close the milestone only after reconciling its issues and verifying that required release work has no unresolved failures.'
    ]
  end

  def self.installation_report(options)
    result = read_evidence(options[:public_install], options[:public_install_sha256], 'public installation evidence')
    version = result['version']
    source = result['sourceCommit']
    latest = result['githubLatest']
    release_url = "#{RELEASE}/tag/#{version}"
    unless result['schemaVersion'] == 1 && result['installation'] == 'passed' && matches?(VERSION, version) &&
           matches?(COMMIT, source) && matches?(VERSION, latest) && result['releaseURL'] == release_url
      raise Error, 'invalid successful public installation evidence'
    end
    intended = options[:intended_latest]
    raise Error, 'supply the approved Latest version' unless matches?(VERSION, intended)
    raise Error, "GitHub Latest #{latest} differs from intended Latest #{intended}" unless latest == intended

    assets = result['assets']
    archive = assets.keys.find { |name| name.end_with?('.xcframework.zip') } if assets.is_a?(Hash)
    build = archive.to_s[/-build([1-9][0-9]*)\.xcframework\.zip\z/, 1]
    names = ReleaseAssets.filenames(version, build) if build
    unless names && assets.keys.sort == names.values.sort && assets.values.all? { |sha| matches?(SHA256, sha) }
      raise Error, 'public installation evidence must identify the five released asset digests'
    end
    samples = result['documentationSamples']
    unless samples.is_a?(Hash) && samples.keys.sort == UndoKitDocumentationReleaseAsset::SITE_SAMPLES.sort &&
           samples.values.all? { |sha| matches?(SHA256, sha) }
      raise Error, 'refresh public installation evidence to include the released documentation samples'
    end

    {
      'schemaVersion' => 1,
      'version' => version,
      'sourceCommit' => source,
      'releaseURL' => release_url,
      'githubPublication' => 'published',
      'githubLatest' => latest,
      'installation' => 'passed',
      'assets' => assets,
      'documentationSamples' => samples,
      'websiteVerification' => 'pending',
      'intendedWebsiteLatest' => intended,
      'observedWebsiteLatest' => nil,
      'lastVerifiedDocumentationVersion' => nil,
      'numberedURL' => "#{SITE}#{numbered_base(version)}#{LANDING}",
      'latestURL' => "#{SITE}/#{LANDING}",
      'workflowURL' => WORKFLOW,
      'workflowInputs' => {
        'version' => version, 'source_sha256' => assets.fetch(names.fetch(:docs)),
        'release_sha256' => assets.fetch(names.fetch(:manifest)), 'publish' => false
      }
    }
  end

  def self.run(arguments)
    operation = arguments.shift
    options = {}
    parser = OptionParser.new do |cli|
      cli.banner = 'Usage: website-handoff.rb prepare|verify --public-install FILE --public-install-sha256 SHA256 --intended-latest VERSION'
      cli.on('--intended-latest VERSION') { |value| options[:intended_latest] = value }
      cli.on('--public-install FILE') { |value| options[:public_install] = value }
      cli.on('--public-install-sha256 SHA256') { |value| options[:public_install_sha256] = value }
      cli.on('--previous-verification FILE') { |value| options[:previous_verification] = value }
      cli.on('--previous-verification-sha256 SHA256') { |value| options[:previous_verification_sha256] = value }
    end
    parser.parse!(arguments)
    raise Error, parser.banner unless %w[prepare verify].include?(operation) && arguments.empty?

    report = installation_report(options)
    if operation == 'verify'
      verify(report, options)
      report['websiteCheckedAt'] = Time.now.utc.iso8601
      complete_verification(report) if report['websiteVerification'] == 'passed'
    else
      report['lastVerifiedDocumentationVersion'] = previous_latest(options)
    end
    puts JSON.pretty_generate(report)
    operation == 'verify' && report['websiteVerification'] != 'passed' ? 1 : 0
  rescue Error, OptionParser::ParseError => error
    warn "Website handoff: #{error.message}"
    1
  end
end

exit WebsiteHandoff.run(ARGV)
