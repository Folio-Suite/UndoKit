# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'pathname'
require 'rexml/document'

module ModuleBoundaries
  class XcodeGraph
    PROJECT = 'UndoKit.xcodeproj'.freeze
    TYPES = {
      'com.apple.product-type.framework' => 'framework',
      'com.apple.product-type.library.static' => 'static library',
      'com.apple.product-type.bundle.unit-test' => 'test'
    }.freeze

    attr_reader :targets

    def initialize(root, graph)
      @root = root
      @objects = graph.fetch('objects')
      # This project uses the same sources and dependencies on every platform.
      # Refuse selectors that would make the structural inventory ambiguous.
      @objects.each do |id, object|
        filtered = object.keys.any? { |key| key.start_with?('platformFilter') }
        settings = object.fetch('buildSettings', {}).keys
        filtered ||= settings.any? { |key| key.match?(/\A(?:EXCLUDED|INCLUDED)_SOURCE_FILE_NAMES\b/) }
        raise Error, "Unsupported conditional Xcode membership in #{id}" if filtered
      end
      config = File.join(@root, 'Project.xcconfig')
      if File.readlines(config).any? { |line| line.match?(/^[ \t]*(?:EXCLUDED|INCLUDED)_SOURCE_FILE_NAMES\b/) }
        raise Error, 'Unsupported conditional Xcode membership in Project.xcconfig'
      end
      project = @objects.fetch(graph.fetch('rootObject'))
      @target_ids = project.fetch('targets')
      @target_names = @target_ids.to_h { |id| [id, @objects.fetch(id).fetch('name')] }
      @products = @target_ids.to_h { |id| [@objects.fetch(id).fetch('productReference'), @target_names.fetch(id)] }
      @paths = {}
      resolve_paths(project.fetch('mainGroup'), '')
      @targets = @target_ids.to_h do |id|
        target = @objects.fetch(id)
        [target.fetch('name'), {
          id: id,
          type: TYPES.fetch(target.fetch('productType'), target.fetch('productType')),
          product: @objects.fetch(target.fetch('productReference')).fetch('path'),
          dependencies: target_dependencies(target),
          links: linked_products(target),
          sources: sources(id, target)
        }]
      end
    end

    def testable?(target, name)
      @scheme ||= REXML::Document.new(File.read(File.join(@root, PROJECT, 'xcshareddata/xcschemes/UndoKit.xcscheme')))
      @scheme.get_elements('Scheme/TestAction/Testables/TestableReference').any? do |entry|
        entry.attributes['skipped'] == 'NO' && references?(entry, target, name)
      end
    end

    def builds_framework?(target)
      @scheme ||= REXML::Document.new(File.read(File.join(@root, PROJECT, 'xcshareddata/xcschemes/UndoKit.xcscheme')))
      @scheme.get_elements('Scheme/BuildAction/BuildActionEntries/BuildActionEntry').any? do |entry|
        %w[buildForTesting buildForRunning buildForArchiving].all? { |flag| entry.attributes[flag] == 'YES' } &&
          references?(entry, target, 'UndoKit')
      end
    end

    private

    def references?(entry, target, name)
      reference = entry.elements['BuildableReference']
      return false unless reference

      reference.attributes['BlueprintIdentifier'] == target.fetch(:id) &&
        reference.attributes['BlueprintName'] == name &&
        reference.attributes['BuildableName'] == target.fetch(:product) &&
        reference.attributes['ReferencedContainer'] == "container:#{PROJECT}"
    end

    def resolve_paths(id, parent)
      object = @objects.fetch(id)
      path = object.fetch('path', '')
      case object.fetch('sourceTree', '<group>')
      when '<group>'
        @paths[id] = File.join(parent, path).delete_prefix('/')
      when 'SOURCE_ROOT'
        @paths[id] = path
      else
        return
      end
      object.fetch('children', []).each { |child| resolve_paths(child, @paths.fetch(id)) }
    end

    def phases(target, type)
      target.fetch('buildPhases').map { |id| @objects.fetch(id) }.select { |phase| phase.fetch('isa') == type }
    end

    def product_name(id)
      @objects.fetch(id).fetch('productName')
    end

    def target_dependencies(target)
      target.fetch('dependencies', []).map do |id|
        dependency = @objects.fetch(id)
        if dependency.key?('target')
          @target_names.fetch(dependency.fetch('target'))
        elsif dependency.key?('productRef')
          name = product_name(dependency.fetch('productRef'))
          name unless name == 'plugin:SwiftLintBuildToolPlugin'
        else
          raise Error, "Xcode #{target.fetch('name')} has an unresolved dependency #{id}"
        end
      end.compact
    end

    def linked_products(target)
      phases(target, 'PBXFrameworksBuildPhase').flat_map do |phase|
        phase.fetch('files').map do |id|
          file = @objects.fetch(id)
          if file.key?('productRef')
            product_name(file.fetch('productRef'))
          else
            reference = file.fetch('fileRef')
            @products.fetch(reference) { @objects.fetch(reference).fetch('path') }
          end
        end
      end
    end

    def sources(id, target)
      source_phases = phases(target, 'PBXSourcesBuildPhase')
      raise Error, "Xcode #{target.fetch('name')} has no Sources build phase" if source_phases.empty?

      explicit = source_phases.flat_map do |phase|
        phase.fetch('files').map do |file_id|
          file = @objects.fetch(file_id)
          reference = file.fetch('fileRef')
          path = @paths.fetch(reference)
          path if File.extname(path) == '.swift'
        end.compact
      end

      synchronized = @paths.keys.flat_map do |group_id|
        group = @objects.fetch(group_id)
        next [] unless group.fetch('isa') == 'PBXFileSystemSynchronizedRootGroup'

        directory = @paths.fetch(group_id)
        exceptions = group.fetch('exceptions', []).flat_map do |exception_id|
          exception = @objects.fetch(exception_id)
          exception['target'] == id ? exception.fetch('membershipExceptions', []) : []
        end.map { |path| File.join(directory, path) }

        if target.fetch('fileSystemSynchronizedGroups', []).include?(group_id)
          swift_files(directory).reject do |file|
            exceptions.any? { |path| file == path || file.start_with?("#{path}/") }
          end
        else
          exceptions.flat_map { |path| swift_files(path) }
        end
      end
      (explicit + synchronized).uniq.sort
    end

    def swift_files(path)
      absolute = File.join(@root, path)
      if File.directory?(absolute)
        Dir.glob(File.join(absolute, '**/*.swift')).select { |file| File.file?(file) }
           .map { |file| Pathname.new(file).relative_path_from(Pathname.new(@root)).to_s }
      elsif File.file?(absolute) && File.extname(absolute) == '.swift'
        [path]
      else
        []
      end
    end
  end
end
