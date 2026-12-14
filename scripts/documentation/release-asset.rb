#!/usr/bin/env ruby
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'fileutils'
require 'optparse'
require 'tmpdir'
require_relative 'site'

module UndoKitDocumentationReleaseAsset
  ROOT_ENTRIES = %w[archive manifest.json producer.json site].freeze
  SITE_SAMPLES = %w[data/documentation/undokit.json data/documentation/undokit/installingundokit.json
                    data/documentation/undokit/historysession.json index/index.json index/navigator.index].freeze
  module_function

  def tar!(*arguments)
    environment = { 'COPYFILE_DISABLE' => '1', 'TAR_OPTIONS' => nil, 'GZIP' => nil }
    output, error, status = Open3.capture3(environment, 'tar', *arguments)
    UndoKitDocumentation.fail!("tar failed: #{error.strip}") unless status.success?
    output
  end

  def validate!(artifact, provenance)
    unless Dir.children(artifact).sort == ROOT_ENTRIES
      UndoKitDocumentation.fail!('candidate must contain only archive, site, producer.json, and manifest.json')
    end

    manifest_path = File.join(artifact, 'manifest.json')
    UndoKitDocumentation.fail!('candidate manifest is missing') unless File.file?(manifest_path) && !File.symlink?(manifest_path)
    manifest = JSON.parse(File.read(manifest_path))
    UndoKitDocumentation.fail!('unsupported artifact manifest schema') unless manifest.fetch('schemaVersion') == 1
    UndoKitDocumentation.fail!('only an original release candidate can be packaged') unless manifest.fetch('channel') == 'release' && !manifest.key?('documentationSourceCommit')
    UndoKitDocumentation.fail!('release documentation must come from a clean source checkout') unless manifest.fetch('sourceDirty') == false

    UndoKitDocumentation.validate_release_identity!(manifest, provenance)
    [File.join(artifact, 'archive'), File.join(artifact, 'site')].each do |root|
      UndoKitDocumentation.fail!('candidate archive and site must be directories') unless File.directory?(root) && !File.symlink?(root)
      paths = Dir.glob(File.join(root, '**', '*'), File::FNM_DOTMATCH).reject { |path| %w[. ..].include?(File.basename(path)) }
      unsafe = paths.find { |path| File.symlink?(path) || (!File.file?(path) && !File.directory?(path)) }
      UndoKitDocumentation.fail!("candidate contains a symlink or special file: #{unsafe}") if unsafe
    end
    producer_path = File.join(artifact, 'producer.json')
    UndoKitDocumentation.fail!('producer provenance must be a regular file') unless File.file?(producer_path) && !File.symlink?(producer_path)
    UndoKitDocumentation.validate_artifact!(artifact, manifest)
  end

  def verify_archive!(archive, provenance, expected_tree: nil)
    # Match the website importer's restrictions before extracting any files.
    paths = tar!('-tzf', archive).lines(chomp: true)
    if paths.uniq.size != paths.size || paths.any? { |name| name.start_with?('/') || name.include?('\\') || name.split('/').include?('..') }
      UndoKitDocumentation.fail!('documentation archive contains a duplicate or unsafe path')
    end
    unless tar!('-tvzf', archive).lines.all? { |entry| entry.start_with?('-', 'd') }
      UndoKitDocumentation.fail!('documentation archive contains a link or special entry')
    end
    Dir.mktmpdir('undokit-docs-import-') do |extracted|
      tar!('-xzf', archive, '-C', extracted, '--no-same-owner')
      validate!(extracted, provenance)
      if expected_tree && UndoKitDocumentation.tree_hash(extracted) != expected_tree
        UndoKitDocumentation.fail!('documentation archive does not preserve the staged artifact')
      end
      yield File.join(extracted, 'site') if block_given?
    end
  end

  def package(options)
    required = %i[artifact release_provenance output]
    missing = required.reject { |key| options[key] }
    UndoKitDocumentation.fail!("missing options: #{missing.join(', ')}") unless missing.empty?

    artifact = File.realpath(options.fetch(:artifact))
    output = File.expand_path(options.fetch(:output))
    provenance = options.fetch(:release_provenance)
    UndoKitDocumentation.fail!('candidate must be a directory') unless File.directory?(artifact)
    UndoKitDocumentation.fail!('output already exists; release assets are immutable') if File.exist?(output) || File.symlink?(output)
    parent = File.dirname(output)
    ancestor = parent
    ancestor = File.dirname(ancestor) until File.exist?(ancestor)
    if (File.realpath(ancestor) + '/').start_with?(artifact + '/')
      UndoKitDocumentation.fail!('output must be outside candidate directory')
    end
    validate!(artifact, provenance)
    expected_tree = UndoKitDocumentation.tree_hash(artifact)
    FileUtils.mkdir_p(parent)
    Dir.mktmpdir('.undokit-release-asset-', parent) do |temporary_directory|
      archive = File.join(temporary_directory, 'documentation.tar.gz')
      tar!('-czf', archive, '-C', artifact, *ROOT_ENTRIES)
      verify_archive!(archive, provenance, expected_tree: expected_tree)
      File.link(archive, output) # Publish the completed file only if the name is still free.
    end
    output
  end

  def run(argv)
    options = {}
    parser = OptionParser.new do |flags|
      flags.banner = 'Usage: scripts/documentation/release-asset.rb --artifact DIR --release-provenance FILE --output FILE'
      flags.on('--artifact DIR') { |value| options[:artifact] = value }
      flags.on('--release-provenance FILE') { |value| options[:release_provenance] = value }
      flags.on('--output FILE') { |value| options[:output] = value }
      flags.on('-h', '--help') { puts flags; return }
    end
    parser.parse!(argv)
    UndoKitDocumentation.fail!("unexpected arguments: #{argv.join(' ')}") unless argv.empty?
    puts "Packaged verified documentation candidate as #{package(options)}"
  rescue StandardError => error
    warn "release-asset: #{error.message}"
    exit 1
  end
end

UndoKitDocumentationReleaseAsset.run(ARGV) if $PROGRAM_NAME == __FILE__
