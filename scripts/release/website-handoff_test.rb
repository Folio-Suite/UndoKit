# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'digest'
require 'fileutils'
require 'json'
require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'tmpdir'

class WebsiteHandoffTest < Minitest::Test
  SCRIPT = File.expand_path('website-handoff.rb', __dir__)
  VERSION = '1.0.2'
  LATEST = '1.1.0'
  SOURCE = 'a' * 40
  RELEASE_URL = 'https://github.com/Folio-Suite/UndoKit/releases/tag/1.0.2'
  ASSETS = {
    'SHA256SUMS' => '1' * 64,
    'UndoKit-1.0.2-build12.xcframework.zip' => '2' * 64,
    'UndoKit-1.0.2-documentation.tar.gz' => '3' * 64,
    'UndoKit-1.0.2-manifest.json' => '4' * 64,
    'UndoKit-1.0.2-qualification.json' => '5' * 64
  }.freeze
  LANDING = 'documentation/undokit/'
  GUIDE = 'documentation/undokit/installingundokit/'
  SYMBOL = 'documentation/undokit/historysession/'

  def setup
    @directory = Dir.mktmpdir('undokit-website-handoff')
    @install = File.join(@directory, 'installation.json')
    @evidence = { 'schemaVersion' => 1, 'version' => VERSION, 'sourceCommit' => SOURCE,
                  'assets' => ASSETS, 'releaseURL' => RELEASE_URL, 'githubLatest' => LATEST,
                  'installation' => 'passed', 'privateEvidence' => '/Users/someone/confidential-note' }
    File.write(@install, JSON.generate(@evidence))
    @digest = Digest::SHA256.file(@install).hexdigest
    @responses = File.join(@directory, 'responses')
    @bin = File.join(@directory, 'bin')
    FileUtils.mkdir_p(@bin)
    curl = File.join(@bin, 'curl')
    File.write(curl, <<~RUBY)
      #!#{RbConfig.ruby} --disable-gems
      url = ARGV.last
      key = if url == 'https://api.github.com/repos/Folio-Suite/UndoKit/releases/latest'
              'github-latest'
            elsif url.start_with?('https://foliosuite.dev/')
              url.delete_prefix('https://foliosuite.dev/').tr('/', '!')
            else
              exit 4
            end
      path = File.join(ENV.fetch('WEBSITE_RESPONSES'), key)
      exit 22 unless File.file?(path)
      STDOUT.binmode
      STDOUT.write(File.binread(path))
      STDOUT.write('200')
    RUBY
    File.chmod(0o755, curl)
  end

  def teardown
    FileUtils.remove_entry(@directory)
  end

  def handoff(operation, *args)
    env = { 'PATH' => "#{@bin}:#{ENV.fetch('PATH')}", 'WEBSITE_RESPONSES' => @responses }
    Open3.capture3(env, RbConfig.ruby, SCRIPT, operation, '--public-install', @install,
                   '--public-install-sha256', @digest, '--intended-latest', LATEST, *args)
  end

  def serve(path, value)
    FileUtils.mkdir_p(@responses)
    File.binwrite(File.join(@responses, path.delete_prefix('/').tr('/', '!')),
                  value.is_a?(String) ? value : JSON.generate(value))
  end

  def serve_live_site
    serve('/github-latest', github_release(LATEST))
    serve('/_documentation/undokit/publication.json', {
      'schemaVersion' => 1, 'latest' => '1.1.0',
      'versions' => [
        { 'version' => '1.0.2', 'basePath' => '/UndoKit/versions/1.0.2/',
          'sourceCommit' => SOURCE, 'routes' => [LANDING, GUIDE, SYMBOL] },
        { 'version' => '1.1.0', 'basePath' => '/UndoKit/versions/1.1.0/',
          'sourceCommit' => 'b' * 40, 'routes' => [LANDING, GUIDE, SYMBOL] }
      ]
    })

    serve_docc('/UndoKit/versions/1.0.2/', '1.0.2')
    serve_docc('/UndoKit/versions/1.1.0/', '1.1.0')
    serve_docc('/', '1.1.0')
    samples = %w[data/documentation/undokit.json data/documentation/undokit/installingundokit.json
                 data/documentation/undokit/historysession.json index/index.json index/navigator.index]
    @evidence['documentationSamples'] = samples.to_h do |path|
      [path, Digest::SHA256.file(File.join(@responses, "UndoKit!versions!1.0.2!" + path.tr('/', '!'))).hexdigest]
    end
    File.write(@install, JSON.generate(@evidence))
    @digest = Digest::SHA256.file(@install).hexdigest
  end

  def test_numbered_content_must_match_the_released_archive_even_with_the_right_registry_commit
    serve_live_site
    serve('/UndoKit/versions/1.0.2/index/navigator.index', 'binary index for another build')
    output, _, status = handoff('verify')
    refute status.success?
    report = JSON.parse(output)
    assert_includes report.dig('websiteErrors', 'numbered'), 'released archive'
    assert_equal '1.1.0', report['lastVerifiedDocumentationVersion']
    refute report.key?('auditEntry')
  end

  def github_release(version)
    { 'tag_name' => version, 'html_url' => "https://github.com/Folio-Suite/UndoKit/releases/tag/#{version}",
      'draft' => false, 'prerelease' => false }
  end

  def test_latest_changes_after_installation_cannot_produce_a_stale_audit
    serve_live_site
    serve('/github-latest', github_release('1.2.0'))
    output, _, status = handoff('verify')
    refute status.success?
    report = JSON.parse(output)
    assert_equal '1.2.0', report['observedGitHubLatest']
    assert_equal 'pending', report['websiteVerification']
    assert_equal '1.1.0', report['lastVerifiedDocumentationVersion']
    assert_includes report.dig('websiteErrors', 'githubLatest'), '1.2.0'
    refute report.key?('auditEntry')
  end

  def serve_docc(base, version)
    shell = <<~HTML
      <!doctype html><script>var baseUrl = "#{base}"</script>
      <script src="#{base}js/index.123.js" defer></script>
      <link href="#{base}css/index.123.css" rel="stylesheet"><div id="app"></div>
    HTML
    [LANDING, GUIDE, SYMBOL].each { |route| serve(base + route, shell) }
    serve(base + 'js/index.123.js', '/* Documentation renderer */')
    serve(base + 'css/index.123.css', 'body { color: black; }')
    reference_guide = { 'kind' => 'article', 'url' => '/' + GUIDE.chomp('/') }
    reference_symbol = { 'kind' => 'symbol', 'url' => '/' + SYMBOL.chomp('/') }
    serve(base + 'data/documentation/undokit.json', {
      'metadata' => { 'title' => 'UndoKit' },
      'references' => { 'installation' => reference_guide, 'session' => reference_symbol },
      'topicSections' => [{ 'identifiers' => %w[installation session] }]
    })
    serve(base + 'data/' + GUIDE.chomp('/') + '.json', {
      'metadata' => { 'title' => 'Installing UndoKit' },
      'primaryContentSections' => [{
        'kind' => 'content', 'content' => [
          { 'type' => 'heading', 'text' => 'Add the source package in Xcode' },
          { 'type' => 'paragraph', 'inlineContent' => [
            { 'type' => 'text', 'text' => "Swift package and XCFramework in #{version}" }
          ] }
        ]
      }]
    })
    serve(base + 'data/' + SYMBOL.chomp('/') + '.json', {
      'metadata' => { 'title' => 'HistorySession', 'symbolKind' => 'class' },
      'identifier' => { 'url' => 'doc://dev.foliosuite.UndoKit/documentation/UndoKit/HistorySession' }
    })
    serve(base + 'index/index.json', {
      'interfaceLanguages' => { 'swift' => [{ 'path' => '/' + LANDING.chomp('/'), 'children' => [
        { 'path' => '/' + GUIDE.chomp('/') }, { 'path' => '/' + SYMBOL.chomp('/') }
      ] }] }
    })
    serve(base + 'index/navigator.index', "binary index for #{version}")
  end

  def test_prepares_an_older_release_handoff_with_reviewed_pins_without_advancing_latest
    serve_live_site
    output, error, status = handoff('prepare')
    assert status.success?, output + error
    report = JSON.parse(output)
    assert_equal 'published', report['githubPublication']
    assert_equal 'passed', report['installation']
    assert_equal 'pending', report['websiteVerification']
    assert_equal RELEASE_URL, report['releaseURL']
    assert_equal '1.1.0', report['intendedWebsiteLatest']
    assert_equal 'https://foliosuite.dev/UndoKit/versions/1.0.2/documentation/undokit/', report['numberedURL']
    assert_equal({ 'version' => '1.0.2', 'source_sha256' => '3' * 64,
                   'release_sha256' => '4' * 64, 'publish' => false }, report['workflowInputs'])
    refute_includes output, '/Users/someone'
  end

  def test_github_cannot_silently_promote_a_backport_over_the_approved_latest
    File.write(@install, JSON.generate(@evidence.merge('githubLatest' => VERSION)))
    @digest = Digest::SHA256.file(@install).hexdigest
    output, error, status = handoff('prepare')
    refute status.success?
    assert_empty output
    assert_includes error, 'GitHub Latest 1.0.2 differs from intended Latest 1.1.0'
  end

  def test_verifies_numbered_backport_and_the_unchanged_latest_documentation
    serve_live_site
    output, error, status = handoff('verify')
    assert status.success?, output + error
    report = JSON.parse(output)
    assert_equal 'passed', report['websiteVerification']
    assert_equal '1.0.2', report['version']
    assert_equal '1.1.0', report['observedWebsiteLatest']
    assert_equal '1.1.0', report['lastVerifiedDocumentationVersion']
  end

  def test_partial_website_failure_preserves_previous_verification_and_can_be_retried
    serve_live_site
    good_output, error, status = handoff('verify')
    assert status.success?, good_output + error
    previous = File.join(@directory, 'last-verified.json')
    File.write(previous, good_output)
    previous_options = ['--previous-verification', previous, '--previous-verification-sha256',
                        Digest::SHA256.hexdigest(good_output)]

    serve('/UndoKit/versions/1.0.2/documentation/undokit/historysession/', '<html>wrong page</html>')
    serve('/index/index.json', { 'interfaceLanguages' => { 'swift' => [] } })
    output, _, failed = handoff('verify', *previous_options)
    refute failed.success?
    report = JSON.parse(output)
    assert_equal 'published', report['githubPublication']
    assert_equal 'pending', report['websiteVerification']
    assert_equal '1.1.0', report['observedWebsiteLatest']
    assert_equal '1.1.0', report['lastVerifiedDocumentationVersion']
    assert_includes report.dig('websiteErrors', 'numbered'), 'refresh shell'
    assert_includes report.dig('websiteErrors', 'latest'), 'search index'
    refute report.key?('auditEntry')

    serve_live_site
    recovered, error, retried = handoff('verify', *previous_options)
    assert retried.success?, recovered + error
    assert_equal 'passed', JSON.parse(recovered)['websiteVerification']
  end

  def test_surfaces_a_latest_mismatch_without_guessing_the_last_verified_version
    serve_live_site
    registry_path = File.join(@responses, '_documentation!undokit!publication.json')
    registry = JSON.parse(File.read(registry_path))
    serve('/_documentation/undokit/publication.json', registry.merge('latest' => '1.0.2'))

    output, _, status = handoff('verify')
    refute status.success?
    report = JSON.parse(output)
    assert_equal '1.0.2', report['observedWebsiteLatest']
    assert_equal '1.1.0', report['githubLatest']
    assert_equal 'passed', report.dig('websiteChecks', 'numbered')
    assert_equal 'pending', report.dig('websiteChecks', 'latest')
    assert_nil report['lastVerifiedDocumentationVersion']
    assert_includes report.dig('websiteErrors', 'latest'), 'does not match GitHub Latest 1.1.0'
  end

  def test_generates_reviewable_public_audit_and_closure_checklist_after_verification
    serve_live_site
    output, error, status = handoff('verify')
    assert status.success?, output + error
    report = JSON.parse(output)
    audit = report.fetch('auditEntry')
    assert_includes audit.fetch('body'), '[UndoKit 1.0.2](https://github.com/Folio-Suite/UndoKit/releases/tag/1.0.2)'
    assert_includes audit.fetch('body'), '`1.1.0`'
    ASSETS.each { |name, sha| assert_includes audit.fetch('body'), "| `#{name}` | `#{sha}` |" }
    assert_equal Digest::SHA256.hexdigest(audit.fetch('body')), audit.fetch('sha256')
    assert_includes report.fetch('closureChecklist').join(' '), 'Keep unfinished forward-ports open'
    refute_includes output, 'confidential-note'
    refute_includes output, @directory
  end

  def test_refuses_search_assets_served_as_html_fallback_pages
    serve_live_site
    serve('/index/navigator.index', '<!doctype html><html>custom 404</html>')
    serve('/UndoKit/versions/1.1.0/index/navigator.index', '<!doctype html><html>custom 404</html>')
    output, _, status = handoff('verify')
    refute status.success?
    report = JSON.parse(output)
    assert_includes report.dig('websiteErrors', 'latest'), 'navigator.index served an HTML page'
    assert_nil report['lastVerifiedDocumentationVersion']
  end

  def test_rejects_modified_installation_evidence_before_preparing_the_handoff
    File.write(@install, JSON.generate(@evidence.merge('githubLatest' => '1.0.2')))
    output, error, status = handoff('prepare')
    refute status.success?
    assert_empty output
    assert_includes error, 'public installation evidence SHA-256 mismatch'
  end
end
