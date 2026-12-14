#!/usr/bin/env ruby
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require_relative 'candidate'
require_relative '../build-support'
require_relative 'forward-port-audit'
require 'securerandom'
require 'tempfile'

class ReleasePreparation
  class Blocked < StandardError; end

  ACTIONS = [
    'Check the clean source, reviewed release line, milestone, published identities and forward-port obligations.',
    'Check the approved local Keychain publisher and obtain full CI for the selected commit.',
    'Prepare or verify the unsigned XCFramework and validate staged release DocC.',
    'Sign locally, retain the original manifest and ZIP, and verify the candidate.'
  ].freeze
  ORIGIN = %r{\A(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/)Folio-Suite/UndoKit(?:\.git)?/?\z}i
  BRANCH = %r{\A(?:main|maintenance/(?:0|[1-9]\d*)\.(?:0|[1-9]\d*))\z}
  REQUIRED = %i[source branch commit version build_number publisher_approval reviews].freeze

  def initialize(options)
    @options = options
  end

  def preview
    checkout!
    Dir.mktmpdir('undokit-preflight-') do |temporary|
      result = preflight(temporary)
      if @remote
        result['inventory'] = @remote.fetch('inventory')
        result['inventoryDigest'] = inventory_digest
      end
      result['blockers'] << 'full CI is required for the selected branch and commit' unless @ci_passed
      gate(result.fetch('blockers')) do
        @root = state_path!
        protect_inputs!
        raise Blocked, 'state directory already exists; use a fresh directory or resume' if File.exist?(@root)
      end if @options[:state]
      result
    end
  rescue StandardError => error
    report([error.message])
  end

  def prepare
    checkout!
    normalize_inputs!
    @root = state_path!
    protect_inputs!
    Dir.mkdir(@root, 0o700)
    with_state_lock(create: true) do
      @state = {'schemaVersion' => 1, 'options' => @options.transform_keys(&:to_s),
                'inputs' => input_hashes, 'failures' => []}
      save_state
      execute
    end
  rescue StandardError => error
    report([error.message])
  end

  def resume
    raise Blocked, 'resume takes only --state' unless @options.keys == [:state]

    with_retained_state { execute }
  rescue StandardError => error
    report([error.message])
  end

  # Review the retained signed output without reassembling it, requesting
  # signing access or starting CI. Hold the same lock through the decision.
  def with_publication_snapshot(publication_tag: nil)
    @publication_tag = publication_tag
    with_retained_state do
      checkout!
      record = @state.fetch('candidate')
      root = verify_retained_tree!(record)
      raise Blocked, 'finish candidate preparation before review' unless @state['verificationLog'] && @state['preflight']

      @options[:publisher_approval] = File.join(root, 'inputs', 'publisher-approval.json')
      Dir.mktmpdir('verify-approval-') do |directory|
        run_logged!('Candidate verification', directory, File.join(__dir__, 'candidate.rb'), 'verify', '--candidate', root)
      end
      check_preflight!(check_identity: false)
      raise Blocked, 'full candidate CI is required' unless @ci_passed

      latest = @remote.fetch('releases').find { |item| item.fetch('isLatest') }.fetch('tagName')
      yield record, @remote.fetch('ci'), @state.fetch('preflight'), latest, @source
    end
  end

  def self.run(argv)
    options = {}
    flags = OptionParser.new do |parser|
      parser.banner = 'Usage: scripts/release/prepare.rb preview|prepare [options], or resume --state DIRECTORY'
      (REQUIRED + %i[assembly docs state reviewed_inventory]).each do |key|
        parser.on("--#{key.to_s.tr('_', '-')} VALUE") { |value| options[key] = value }
      end
      parser.on('-h', '--help') { puts parser; return 0 }
    end
    command = argv.shift
    argv.unshift(command) if %w[-h --help].include?(command)
    flags.parse!(argv)
    unless argv.empty? && %w[preview prepare resume].include?(command)
      raise OptionParser::InvalidArgument, flags.to_s
    end

    ENV['GIT_OPTIONAL_LOCKS'] = '0'
    ENV['GIT_NO_REPLACE_OBJECTS'] = '1'
    result = new(options).public_send(command)
    puts JSON.pretty_generate(result)
    result.fetch('blockers').empty? ? 0 : 1
  rescue Blocked, ArgumentError, OptionParser::ParseError, SystemCallError => error
    warn "prepare: #{error.message}"
    1
  end

  private

  def with_retained_state
    @root = state_path!
    with_state_lock do
      @state = UndoKitCandidate.json(File.join(@root, 'state.json'))
      raise Blocked, 'unsupported preparation state' unless @state.fetch('schemaVersion') == 1

      @options = @state.fetch('options').transform_keys(&:to_sym)
      raise Blocked, 'use the original preparation directory' unless @options[:state] == @root

      yield
    end
  end

  def state_path!
    raise Blocked, 'supply --state with a directory outside the source checkout' unless @options[:state]

    path = File.expand_path(@options.fetch(:state))
    raise Blocked, 'state directory cannot be a symbolic link' if File.symlink?(path)

    File.join(File.realpath(File.dirname(path)), File.basename(path))
  end

  def normalize_inputs!
    @options[:source] = @source
    %i[publisher_approval reviews docs assembly].each do |key|
      @options[key] = external_input!(key) if @options[key]
    end
    @options[:state] = state_path!
  end

  def protect_inputs!
    %i[source publisher_approval reviews docs assembly].each do |key|
      input = @options[key]
      next unless input && File.exist?(input)

      input = File.realpath(input)
      if @root == input || @root.start_with?(input + '/') || input.start_with?(@root + '/')
        raise Blocked, 'state directory must be separate from the checkout and retained inputs'
      end
    end
  end

  def with_state_lock(create: false)
    path = File.join(@root, 'prepare.lock')
    raise Blocked, 'state directory is missing' unless File.directory?(@root)
    raise Blocked, 'preparation lock cannot be a symbolic link' if File.symlink?(path)

    flags = create ? File::RDWR | File::CREAT : File::RDWR
    File.open(path, flags, 0o600) do |lock|
      raise Blocked, 'another preparation process is using this state' unless lock.flock(File::LOCK_EX | File::LOCK_NB)
      yield
    end
  end

  def input_hashes
    inputs = {'options' => @options.transform_keys(&:to_s), 'sourceTree' => git('rev-parse', 'HEAD^{tree}')}
    %i[publisher_approval reviews].each do |key|
      inputs[key.to_s] = Digest::SHA256.file(external_input!(key)).hexdigest
    end
    %i[docs assembly].each do |key|
      inputs[key.to_s] = UndoKitCandidate.safe_tree!(external_input!(key)) if @options[key]
    end
    inputs['tools'] = %w[prepare.rb preflight.rb candidate.rb forward-port-audit.rb forward-port-audit-reviews.rb
                         ../maintenance/release-lines.rb ../maintenance/forward-ports.rb ../xcframework/assembly.rb ../build-support.rb].to_h do |file|
      [file, Digest::SHA256.file(File.join(__dir__, file)).hexdigest]
    end
    inputs
  end

  def save_state
    Tempfile.create(['state-', '.json'], @root) do |temporary|
      temporary.write(JSON.pretty_generate(@state) + "\n")
      temporary.flush
      temporary.fsync
      File.rename(temporary.path, File.join(@root, 'state.json'))
    end
  end

  def execute
    @phase = 'preflight'
    checkout!
    protect_inputs!
    verify_inputs!

    check_preflight!(check_identity: !candidate_available?, check_artifacts: true)
    @phase = 'full CI'
    ci = @ci_passed ? @remote.fetch('ci') : @github.ensure_ci(branch: @options[:branch], commit: @options[:commit])
    raise Blocked, 'full CI did not pass on the selected branch and commit' unless full_ci?(ci)
    @state['ci'] = ci
    save_state

    @phase = 'assembly'
    assembly = prepare_assembly
    @phase = 'before signing'
    # Assembly can outlive the release observations. Refresh before using a
    # signing key or returning a completed candidate to the maintainer.
    reconfirm_candidate!

    @phase = 'candidate'
    prepare_candidate(assembly)
    @phase = 'verification'
    candidate = @state.fetch('candidate')
    verify_retained_tree!(candidate)
    log_dir = Dir.mktmpdir('verification-', @root)
    run_logged!('Candidate verification', log_dir, File.join(__dir__, 'candidate.rb'),
                'verify', '--candidate', candidate.fetch('path'))
    @state['verificationLog'] = File.join(log_dir, 'command.log')
    save_state
    @phase = 'final preflight'
    reconfirm_candidate!
    @state['ci'] = @remote.fetch('ci')
    save_state
    candidate.merge(report, 'candidate' => candidate.fetch('path'), 'ci' => @state.fetch('ci'),
                    'state' => @root, 'qualificationStatus' => 'not-yet-qualified')
  rescue StandardError => error
    @state.fetch('failures') << {'phase' => @phase, 'error' => error.message, 'atUTC' => Time.now.utc.iso8601}
    save_state
    report([error.message]).merge('state' => @root, 'phase' => @phase)
  end

  def verify_inputs!
    unless input_hashes == @state.fetch('inputs')
      raise Blocked, 'preparation inputs changed; start a new candidate and repeat applicable checks'
    end
  end

  def inventory_identities
    @remote.fetch('inventory').reject { |key, _| key == 'observedAtUTC' }
  end

  def inventory_digest
    Digest::SHA256.hexdigest(JSON.generate(inventory_identities))
  end

  def reconfirm_candidate!
    checkout!
    check_preflight!(check_identity: false)
    raise Blocked, 'full CI is no longer confirmed; resume after verifying CI' unless @ci_passed
    verify_inputs!
  end

  def check_preflight!(check_identity:, check_artifacts: false)
    directory = Dir.mktmpdir('preflight-', @root)
    result = preflight(directory, check_identity: check_identity, check_artifacts: check_artifacts)
    UndoKitCandidate.write_json(File.join(directory, 'result.json'), result)
    unless result.fetch('blockers').empty?
      raise Blocked, result.fetch('blockers').join("\n")
    end

    unless @options[:reviewed_inventory] == inventory_digest
      raise Blocked, 'supply the current reviewed inventory digest from preview with --reviewed-inventory'
    end

    inventory = File.join(directory, 'published-inventory.json')
    binding = {
      'registrySHA256' => Digest::SHA256.hexdigest(@registry),
      'inventory' => inventory_identities,
      'milestone' => @remote.fetch('milestone'),
      'forwardPortAudit' => @audit
    }
    if @state['preflight']
      unless @state.fetch('preflight') == binding
        raise Blocked, 'reviewed release inputs changed; start a new candidate and repeat applicable checks'
      end
      unless Digest::SHA256.file(@state.fetch('inventoryPath')).hexdigest == @state.fetch('inventorySHA256')
        raise Blocked, 'retained published inventory changed; start a new candidate'
      end
      return
    end

    @state.merge!('preflight' => binding, 'inventoryPath' => inventory,
                  'inventorySHA256' => Digest::SHA256.file(inventory).hexdigest)
    save_state
  end

  def prepare_assembly
    if @state['assembly']
      return verify_retained_tree!(@state.fetch('assembly'))
    end

    assembly = @options[:assembly] || @state['assemblyAttempt']
    unless assembly && (@options[:assembly] || File.file?(File.join(assembly, 'provenance.sha256')))
      directory = Dir.mktmpdir('assembly-', @root)
      run_id = SecureRandom.hex(8)
      candidate_name = "#{@options[:version]}-#{@options[:build_number]}-#{@options[:commit][0, 12]}-#{run_id}"
      build_root = UndoKitBuild.root
      assembly = File.join(build_root, 'XCFramework', 'Candidates', candidate_name)
      @state['assemblyAttempt'] = assembly
      save_state
      run_logged!('XCFramework assembly', directory, File.join(@source, 'scripts', 'assemble-xcframework.rb'),
                  '--version', @options.fetch(:version), '--build-number', @options.fetch(:build_number),
                  '--run-id', run_id, environment: {'UNDOKIT_DERIVED_DATA' => build_root})
    end
    UndoKitCandidate.assembly!(@options.merge(assembly: assembly))
    @state['assembly'] = {'path' => assembly, 'treeSHA256' => UndoKitCandidate.safe_tree!(assembly)}
    save_state
    assembly
  end

  def candidate_available?
    return true if @state['candidate']

    attempt = @state['candidateAttempt']
    attempt && File.file?(File.join(attempt, 'manifest.json')) && File.file?(File.join(attempt, 'manifest.sha256')) &&
      !File.exist?(File.join(attempt, 'preparation-failure.json'))
  end

  def prepare_candidate(assembly)
    return if @state['candidate']

    unless candidate_available?
      directory = Dir.mktmpdir('signing-', @root)
      @state['candidateAttempt'] = File.join(directory, 'candidate')
      save_state
      arguments = @options.slice(:source, :commit, :version, :build_number, :docs, :publisher_approval)
      arguments.merge!(assembly: assembly, published_inventory: @state.fetch('inventoryPath'),
                       output: @state.fetch('candidateAttempt'))
      flags = arguments.flat_map { |key, value| ["--#{key.to_s.tr('_', '-')}", value] }
      run_logged!('Candidate preparation', directory, File.join(__dir__, 'candidate.rb'), 'prepare', *flags)
    end

    path = @state.fetch('candidateAttempt')
    verify_candidate_inputs!(path)
    manifest_path = File.join(path, 'manifest.json')
    manifest = UndoKitCandidate.json(manifest_path)
    @state['candidate'] = {'path' => path, 'treeSHA256' => UndoKitCandidate.safe_tree!(path),
                           'manifestSHA256' => Digest::SHA256.file(manifest_path).hexdigest,
                           'candidateID' => manifest.fetch('candidateID'), 'archiveSHA256' => manifest.fetch('archiveSHA256')}
    save_state
  end

  def verify_candidate_inputs!(path)
    inputs = File.join(path, 'inputs')
    expected_files = {
      'publisher-approval.json' => @state.fetch('inputs').fetch('publisher_approval'),
      'published-inventory.json' => @state.fetch('inventorySHA256')
    }
    expected_trees = {
      'assembly' => @state.fetch('assembly').fetch('treeSHA256'),
      'documentation' => @state.fetch('inputs').fetch('docs')
    }
    files_match = expected_files.all? { |file, sha| Digest::SHA256.file(File.join(inputs, file)).hexdigest == sha }
    trees_match = expected_trees.all? { |tree, sha| UndoKitCandidate.safe_tree!(File.join(inputs, tree)) == sha }
    unless files_match && trees_match
      raise Blocked, 'retained candidate inputs differ from preflight; start a new candidate and repeat applicable checks'
    end
  end

  def verify_retained_tree!(record)
    path = record.fetch('path')
    unless UndoKitCandidate.safe_tree!(path) == record.fetch('treeSHA256')
      raise Blocked, "retained output changed at #{path}; start a new candidate and repeat applicable checks"
    end
    path
  end

  def run_logged!(name, directory, script, *arguments, environment: {})
    log = File.join(directory, 'command.log')
    success = system(environment, RbConfig.ruby, script, *arguments, chdir: @source, out: log, err: [:child, :out])
    raise Blocked, "#{name} failed; see #{log}" unless success
  end

  def checkout!
    missing = REQUIRED.reject { |field| @options[field] }
    raise Blocked, "missing options: #{missing.join(', ')}" unless missing.empty?
    raise Blocked, 'branch must be main or maintenance/MAJOR.MINOR' unless BRANCH === @options[:branch]
    raise Blocked, 'version must use plain MAJOR.MINOR.PATCH form' unless ReleaseLines::VERSION === @options[:version]
    raise Blocked, 'build number must be a positive integer' unless ReleaseLines::BUILD === @options[:build_number]

    @source = File.realpath(@options.fetch(:source))
    raise Blocked, 'source must be the root of the Git checkout' unless File.realpath(git('rev-parse', '--show-toplevel')) == @source
    actual_branch = git('branch', '--show-current')
    raise Blocked, "checkout branch must be #{@options[:branch]} (found #{actual_branch.empty? ? 'detached HEAD' : actual_branch})" unless actual_branch == @options[:branch]
    raise Blocked, 'origin must be Folio-Suite/UndoKit on GitHub' unless ORIGIN === git('remote', 'get-url', 'origin')

    UndoKitCandidate.source!(@options.merge(source: @source))
    config = git('show', 'HEAD:Project.xcconfig')
    unless config.scan(/^CURRENT_PROJECT_VERSION[ \t]*=[ \t]*([1-9]\d*)[ \t]*$/).flatten == [@options[:build_number]]
      raise Blocked, 'build number must match CURRENT_PROJECT_VERSION in the selected commit'
    end
  end

  def preflight(directory, check_identity: true, check_artifacts: true)
    blockers = []
    @remote = nil
    gate(blockers) do
      require_relative 'preflight'
      @github ||= ReleasePreflight.new
      @remote = @github.snapshot(branch: @options[:branch], commit: @options[:commit],
                                 version: @options[:version], source: @source, publication_tag: @publication_tag)
    end
    @ci_passed = @remote && full_ci?(@remote['ci'])
    if @remote
      blockers.concat(@remote.fetch('blockers'))
      gate(blockers) { validate_registry!(@remote.fetch('branchTips')) }
      gate(blockers) { check_inventory!(directory, @remote.fetch('inventory')) }
      gate(blockers) { audit!(directory, @remote.fetch('releases')) } if @registry
    end
    gate(blockers) do
      approval = UndoKitCandidate.approval!(external_input!(:publisher_approval))
      UndoKitCandidate.signing_identity!(approval) if check_identity
    end
    if check_artifacts
      gate(blockers) do
        docs = external_input!(:docs)
        UndoKitCandidate.docs!(docs, @options)
        UndoKitCandidate.safe_tree!(docs)
      end
      gate(blockers) do
        assembly = external_input!(:assembly)
        UndoKitCandidate.assembly!(@options.merge(source: @source, assembly: assembly))
      end if @options[:assembly]
    end

    report(blockers).merge('ci' => @ci_passed ? @remote.fetch('ci') : {'status' => 'required'})
  end

  def gate(blockers)
    yield
  rescue StandardError => error
    blockers << error.message
  end

  def full_ci?(ci)
    ci && ci['id'] && ci['full'] == true && ci['status'] == 'completed' && ci['conclusion'] == 'success' &&
      ci['headSha'] == @options[:commit] && ci['headBranch'] == @options[:branch]
  end

  def validate_registry!(tips)
    @registry = nil
    unless tips[@options[:branch]] == @options[:commit]
      raise Blocked, 'selected commit must match the live branch tip'
    end

    verify_tracking_ref!('main', tips)
    registry = UndoKitCandidate.capture('git', '--no-optional-locks', '-C', @source, 'show',
                                       "refs/remotes/origin/main:#{ForwardPortAudit::REGISTRY}")
    snapshot = ReleaseLines::Snapshot.new(JSON.parse(registry))
    snapshot.lines.each_value do |entry|
      verify_tracking_ref!(entry.fetch('branch'), tips) unless entry['pendingBranchCreation']
    end
    line = snapshot.lines.values.find { |entry| entry['branch'] == @options[:branch] }
    unless line && !line['pendingBranchCreation'] && line['targetVersion'] == @options[:version]
      raise Blocked, 'selected branch and version must match a prepared target in the reviewed release registry'
    end

    @registry = registry
  end

  def verify_tracking_ref!(branch, tips)
    tip = tips[branch]
    local = git('rev-parse', '--verify', "refs/remotes/origin/#{branch}^{commit}")
    unless ReleaseLines::COMMIT === tip && local == tip
      raise Blocked, "refresh refs/remotes/origin/#{branch} to match the live branch before preparing"
    end
  rescue ArgumentError
    raise Blocked, "refresh refs/remotes/origin/#{branch} to match the live branch before preparing"
  end

  def check_inventory!(directory, inventory)
    path = File.join(directory, 'published-inventory.json')
    UndoKitCandidate.write_json(path, inventory)
    UndoKitCandidate.inventory!(@options.merge(source: @source, published_inventory: path), publication_tag: @publication_tag)
  end

  def audit!(directory, releases)
    path = File.join(directory, 'github-releases.json')
    UndoKitCandidate.write_json(path, releases)
    @audit = ForwardPortAudit.new(@options.merge(root: @source, ref_prefix: 'refs/remotes/origin', publication_tag: @publication_tag,
                                                  releases: path, reviews: external_input!(:reviews))).check
    UndoKitCandidate.write_json(File.join(directory, 'forward-port-audit.json'), @audit)
    return if @audit['status'] == 'pass'

    details = @audit.fetch('historyErrors').map { |record| record.fetch('reason') }
    raise Blocked, "forward-port audit #{@audit.fetch('status')}: #{details.empty? ? 'resolve the obligations due for this candidate' : details.join('; ')}"
  end

  def external_input!(key)
    path = @options[key]
    label = key.to_s.tr('_', '-')
    raise Blocked, "supply --#{label} with retained evidence outside the source checkout" unless path

    path = File.realpath(path)
    if path == @source || path.start_with?(@source + File::SEPARATOR)
      raise Blocked, "--#{label} must be outside the source checkout"
    end

    path
  end

  def git(*arguments)
    UndoKitCandidate.capture('git', '--no-optional-locks', '-C', @source, *arguments).strip
  end

  def report(blockers = [])
    {'actions' => ACTIONS, 'blockers' => blockers}
  end
end

exit ReleasePreparation.run(ARGV) if $PROGRAM_NAME == __FILE__
