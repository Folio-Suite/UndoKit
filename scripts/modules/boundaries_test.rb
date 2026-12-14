# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'fileutils'
require 'json'
require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'tmpdir'

class ModuleBoundariesTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  CLI = File.join(__dir__, 'boundaries.rb')
  PROJECT = 'UndoKit.xcodeproj/project.pbxproj'.freeze
  SCHEME = 'UndoKit.xcodeproj/xcshareddata/xcschemes/UndoKit.xcscheme'.freeze
  POLICY = 'scripts/modules/policy.json'.freeze

  def setup
    @fixture = Dir.mktmpdir('undokit-module-fixture-')
    modules = JSON.parse(File.read(File.join(ROOT, POLICY))).keys
    (modules + %w[Package.swift Project.xcconfig .swiftlint.yml scripts/scale] + [PROJECT, SCHEME, POLICY]).each do |path|
      destination = File.join(@fixture, path)
      FileUtils.mkdir_p(File.dirname(destination))
      FileUtils.cp_r(File.join(ROOT, path), destination)
    end
  end

  def teardown
    FileUtils.remove_entry(@fixture)
  end

  def test_ignores_non_import_syntax
    write('UndoKitPersistence/Probe.swift', <<~SWIFT)
      /* import UIKit */
      let documentation = """
      import SwiftUI
      """
      #if os(macOS)
      internal import struct Foundation.Date
      #elseif os(iOS)
      import Foundation
      #endif
    SWIFT
    output, status = run_check
    assert status.success?, output
  end

  def test_rejects_undeclared_peer_reverse_and_platform_imports_in_conditional_branches
    # The test target can see a compiled sibling but has no declared dependency on it.
    edit(POLICY) do |text|
      policy = JSON.parse(text)
      policy.fetch('UndoKitTests').fetch('imports') << 'UndoKitPersistence'
      JSON.generate(policy)
    end
    write('UndoKitTests/Probe.swift', "#if os(iOS) && canImport(UndoKitPersistence)\nimport UndoKitPersistence\n#endif\n")
    write('UndoKitPersistence/Probe.swift', <<~SWIFT)
      #if os(macOS)
      internal import UndoKit
      #elseif os(iOS)
      import UIKit
      #endif
    SWIFT
    check_fails(
      'UndoKitTests/Probe.swift:2: UndoKitTests may not import UndoKitPersistence',
      'UndoKitPersistence/Probe.swift:2: UndoKitPersistence may not import UndoKit',
      'UndoKitPersistence/Probe.swift:4: UndoKitPersistence may not import UIKit'
    )
  end

  def test_rejects_a_new_private_library_without_its_tests
    edit(POLICY) do |text|
      JSON.generate(JSON.parse(text).merge('UndoKitPeer' => { 'imports' => ['Foundation'], 'dependencies' => [] }))
    end
    check_fails('Missing required module policies: UndoKitPeerTests')
  end

  def test_rejects_an_unapproved_swiftpm_dependency
    edit('Package.swift') do |text|
      text.sub('dependencies: ["UndoKit", "ScaleWorkload"]', 'dependencies: ["UndoKit", "ScaleWorkload", "UndoKitPersistence"]')
    end
    check_fails('SwiftPM UndoKitTests: unexpected dependency UndoKitPersistence')
  end

  def test_rejects_a_dependency_missing_on_one_platform
    edit('Package.swift') do |text|
      text.sub('dependencies: ["UndoKitPersistence"]',
               'dependencies: [.target(name: "UndoKitPersistence", condition: .when(platforms: [.macOS]))]')
    end
    check_fails('conditional dependency UndoKitPersistence')
  end

  def test_rejects_platform_specific_exclusions
    edit_project do |_project, objects|
      config = objects.values.find { |object| object['isa'] == 'XCBuildConfiguration' }
      config.fetch('buildSettings')['EXCLUDED_SOURCE_FILE_NAMES[sdk=iphoneos*]'] = 'StoreFiles.swift'
    end
    check_fails('conditional Xcode membership')
  end

  def test_rejects_an_unapproved_xcode_link
    edit_project do |_project, objects|
      test = native_target(objects, 'UndoKitTests')
      persistence = native_target(objects, 'UndoKitPersistence')
      frameworks = test.fetch('buildPhases').map { |id| objects.fetch(id) }.find do |phase|
        phase.fetch('isa') == 'PBXFrameworksBuildPhase'
      end
      objects['fixtureIllegalLink'] = { 'isa' => 'PBXBuildFile', 'fileRef' => persistence.fetch('productReference') }
      frameworks.fetch('files') << 'fixtureIllegalLink'
    end
    check_fails('Xcode UndoKitTests link phase: unexpected library UndoKitPersistence')
  end

  def test_rejects_a_test_bundle_missing_from_the_package
    edit('Package.swift') do |text|
      text.sub(/ +\.testTarget\(name: "UndoKitPersistenceTests",[^\n]+\n[^\n]+\n/, '')
    end
    check_fails('SwiftPM target membership: missing target UndoKitPersistenceTests')
  end

  def test_rejects_a_test_bundle_disabled_in_the_xcode_scheme
    edit(SCHEME) do |text|
      text.sub(/(skipped = ")NO("[^<]+<BuildableReference[^>]+BlueprintName = "UndoKitPersistenceTests")/, '\1YES\2')
    end
    check_fails('Xcode shared scheme does not run UndoKitPersistenceTests')
  end

  def test_rejects_sources_present_only_in_the_package
    write('UndoKitPersistence/Probe.swift', "import Foundation\n")
    edit_project do |_project, objects|
      id, target = objects.find { |_key, object| object['name'] == 'UndoKitPersistence' && object['isa'] == 'PBXNativeTarget' }
      group = objects.fetch(target.fetch('fileSystemSynchronizedGroups').first)
      objects['fixtureSourceExclusion'] = {
        'isa' => 'PBXFileSystemSynchronizedBuildFileExceptionSet', 'target' => id,
        'membershipExceptions' => ['Probe.swift']
      }
      group.fetch('exceptions') << 'fixtureSourceExclusion'
    end
    check_fails('SwiftPM UndoKitPersistence source membership: unexpected source UndoKitPersistence/Probe.swift')
  end

  def test_rejects_sources_missing_from_lint
    write('UndoKitPersistence/Probe.swift', "import Foundation\n")
    edit('.swiftlint.yml') { |text| text + "\nexcluded:\n  - UndoKitPersistence/Probe.swift\n" }
    check_fails('SwiftLint omits UndoKitPersistence source UndoKitPersistence/Probe.swift')
  end

  def test_rejects_a_test_missing_from_both_graphs
    write('UndoKitPersistenceTests/Probe.swift', "import XCTest\n")
    edit('Package.swift') do |text|
      text.sub('path: "UndoKitPersistenceTests")', 'path: "UndoKitPersistenceTests", exclude: ["Probe.swift"])')
    end
    edit_project do |_project, objects|
      id, target = objects.find { |_key, object| object['name'] == 'UndoKitPersistenceTests' && object['isa'] == 'PBXNativeTarget' }
      group = objects.fetch(target.fetch('fileSystemSynchronizedGroups').first)
      objects['fixtureTestExclusion'] = {
        'isa' => 'PBXFileSystemSynchronizedBuildFileExceptionSet', 'target' => id, 'membershipExceptions' => ['Probe.swift']
      }
      group['exceptions'] = ['fixtureTestExclusion']
    end
    check_fails('SwiftPM UndoKitPersistenceTests files on disk: missing source UndoKitPersistenceTests/Probe.swift')
  end

  private

  def native_target(objects, name)
    objects.values.find { |object| object['isa'] == 'PBXNativeTarget' && object['name'] == name }
  end

  def write(path, text)
    File.write(File.join(@fixture, path), text)
  end

  def edit(path)
    text = File.read(File.join(@fixture, path))
    updated = yield(text)
    refute_equal text, updated, "Fixture mutation missed #{path}"
    write(path, updated)
  end

  def edit_project
    output, status = Open3.capture2e('plutil', '-convert', 'json', '-o', '-', File.join(@fixture, PROJECT))
    assert status.success?, output
    graph = JSON.parse(output)
    objects = graph.fetch('objects')
    yield(objects.fetch(graph.fetch('rootObject')), objects)
    write(PROJECT, JSON.generate(graph))
  end

  def run_check
    Open3.capture2e(RbConfig.ruby, CLI, '--root', @fixture)
  end

  def check_fails(*messages)
    output, status = run_check
    refute status.success?, output
    messages.each { |message| assert_includes output, message }
  end
end
