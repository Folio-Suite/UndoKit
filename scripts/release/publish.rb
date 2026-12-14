#!/usr/bin/env ruby
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require_relative 'approval'
require_relative 'publication-remote'
require_relative 'publication-tag'

class ReleasePublication
  class Blocked < StandardError; end

  def self.run(argv)
    options = {}
    required = ReleaseApproval::COMMON + [:record_sha256]
    parser = OptionParser.new do |flags|
      flags.banner = 'Usage: ruby scripts/release/publish.rb [approval verification options]'
      (required + [:issue]).each do |key|
        flags.on("--#{key.to_s.tr('_', '-')} VALUE") do |value|
          raise Blocked, "duplicate option #{key}" if options.key?(key)
          options[key] = value
        end
      end
      flags.on('-h', '--help') { puts flags; return 0 }
    end
    parser.parse!(argv)
    raise Blocked, parser.to_s unless argv.empty? && (required - options.keys).empty?
    raise Blocked, 'use a trusted local checkout' if ENV.key?('GITHUB_ACTIONS')

    puts JSON.pretty_generate(new(options).publish)
    0
  rescue Blocked, ReleaseApproval::Invalid, PublicationRemote::Invalid, PublicationTag::Invalid => error
    warn "publish: #{error.message}"
    1
  rescue StandardError => error
    warn "publish: cannot verify publication inputs or remote state (#{error.class})"
    1
  end

  def initialize(options)
    @options = options
    @remote = PublicationRemote.new
    @path = File.join(options.fetch(:state), 'publication.json')
  end

  def publish
    path = File.join(Dir.home, '.undokit-publication.lock')
    File.open(path, File::RDWR | File::CREAT | File::NOFOLLOW, 0o600) do |lock|
      raise Blocked, 'another publication is in progress' unless lock.flock(File::LOCK_EX | File::LOCK_NB)
      promote
    end
  end

  private

  def promote
    @remote.immutable!
    approval = ReleaseApproval.new(@options)
    if File.exist?(@path)
      load_plan(*approval.recorded_release)
      row = @remote.release(@plan.fetch('tag'))
      return verify_publication if row && row['draft'] == false
      recover_creation(row) if @progress['lastCompletedStep'] == 'approved'
      verify_draft(row)
      @tag.verify(@progress['tagObject']) if @progress['tagObject']
      verify_tag if @progress['tagPublic']
    end
    with_approval(approval) do
      verify_tag if @remote.tag(@plan.fetch('tag')) || @progress['tagPublic']
      resume_draft
    end
    # Uploads and local signing can outlive CI, inventory and approval.
    with_approval(approval) do |source|
      check_complete_draft
      unless @remote.tag(@plan.fetch('tag')) || @progress['tagPublic']
        @progress['tagObject'] ||= @tag.sign(source)
        save('signed tag')
        verify_draft(@remote.release(@plan.fetch('tag')))
        @tag.push(@progress.fetch('tagObject'))
      end
      verify_tag
      @progress['tagPublic'] = true
      save('public tag')
    end
    with_approval(approval) do
      check_complete_draft
      verify_tag
      @remote.publish(@progress.fetch('releaseID'), @plan.fetch('latest'))
      verify_publication
    end
  rescue StandardError => error
    raise unless @progress && @progress['tagObject']

    detail = error.is_a?(PublicationRemote::Invalid) || error.is_a?(Blocked) ? error.message : error.class.name
    raise Blocked, "#{detail}. Check public tag #{@plan.fetch('tag')} before retrying. Last completed step was #{@progress['lastCompletedStep']}"
  end

  def with_approval(approval)
    approval.execute('verify', publication_tag: @progress && @progress['tagObject']) do |plan, notes, source|
      load_plan(plan, notes)
      @remote.immutable!
      verify_latest(plan.fetch('previousLatest'))
      yield source
    end
  end

  def load_plan(plan, notes)
    @plan = plan
    @fields = {'tag_name' => plan.fetch('tag'), 'target_commitish' => plan.fetch('sourceCommit'),
               'name' => "UndoKit #{plan.fetch('tag')}", 'body' => notes, 'prerelease' => false}
    @progress = progress
    @tag = PublicationTag.new(@options.fetch(:state), plan.fetch('tag'), plan.fetch('sourceCommit'))
  end

  def verify_tag
    raise Blocked, 'unexpected public tag' unless @progress['tagObject']
    signed = @tag.verify(@progress.fetch('tagObject'))
    raise Blocked, 'missing or moved public tag' unless @remote.tag(@plan.fetch('tag')) == signed
  end

  def verify_latest(expected)
    latest = @remote.latest
    unless latest.fetch('tag_name') == expected && (latest.fetch('id') == @progress['releaseID']) == (expected == @plan['tag'])
      raise Blocked, 'unexpected Latest release'
    end
  end

  def verify_publication
    verify_tag
    row = @remote.release(@plan.fetch('tag'))
    url = "https://github.com/Folio-Suite/UndoKit/releases/tag/#{@plan.fetch('tag')}"
    unless row && row['id'] == @progress.fetch('releaseID') && row['draft'] == false &&
           row['immutable'] == true && row['html_url'] == url && row.slice(*@fields.keys) == @fields
      raise Blocked, 'published release missing, mutable or changed'
    end
    verify_latest(@plan.fetch('latest') ? @plan.fetch('tag') : @plan.fetch('previousLatest'))
    unless @remote.verify_assets(row.fetch('id'), @plan.fetch('assets')) == @plan.fetch('assets')
      raise Blocked, 'incomplete published release'
    end
    @progress['releaseURL'] = url
    save('verified publication')
  end

  def progress
    raise Blocked, 'invalid publication state' if File.symlink?(@path)
    identity = @plan.slice('candidateID', 'sourceCommit', 'tag', 'frameworkBuildNumber', 'ci', 'latest', 'inventorySHA256')
                    .merge('recordSHA256' => @options.fetch(:record_sha256))
    return identity unless File.exist?(@path)

    saved = JSON.parse(File.read(@path))
    raise Blocked, 'publication state belongs to another approval' unless saved.slice(*identity.keys) == identity
    saved
  end

  def save(step)
    @progress['lastCompletedStep'] = step
    Tempfile.create('publication-', @options.fetch(:state)) do |file|
      file.write(JSON.pretty_generate(@progress) + "\n")
      file.fsync
      File.rename(file.path, @path)
    end
    @progress
  end

  def verify_draft(row)
    id = row && row['id']
    unless id.is_a?(Integer) && id.positive? && id == @progress['releaseID'] &&
           row['draft'] == true && row.slice(*@fields.keys) == @fields
      raise Blocked, 'missing, unexpected or changed draft'
    end
    id
  end

  def check_complete_draft
    id = verify_draft(@remote.release(@plan.fetch('tag')))
    assets = @plan.fetch('assets')
    @progress['assets'] = @remote.verify_assets(id, assets)
    raise Blocked, 'incomplete draft' unless @progress['assets'] == assets
    save('verified draft') unless @progress['tagPublic']
  end

  def recover_creation(row)
    unless row && !@progress.key?('releaseID') && row.fetch('assets').empty?
      raise Blocked, 'unresolved draft creation, inspect GitHub before continuing'
    end
    @progress['releaseID'] = row.fetch('id')
    verify_draft(row)
    save('draft')
  end

  def resume_draft
    row = @remote.release(@plan.fetch('tag'))
    unless row
      raise Blocked, 'missing draft, inspect earlier creation attempt' if @progress['lastCompletedStep']

      save('approved')
      row = @remote.create(@fields.merge('draft' => true))
      @progress['releaseID'] = row.fetch('id')
      verify_draft(row)
      save('draft')
      row = @remote.release(@plan.fetch('tag'))
    end
    id = verify_draft(row)
    assets = @plan.fetch('assets')
    present = @remote.verify_assets(id, assets)
    (assets.keys - present.keys).sort.each do |name|
      path = File.join(@options.fetch(:package), 'assets', name)
      @remote.upload(id, name, path, assets.fetch(name))
      save("uploaded #{name}")
    end
  end
end

exit ReleasePublication.run(ARGV) if $PROGRAM_NAME == __FILE__
