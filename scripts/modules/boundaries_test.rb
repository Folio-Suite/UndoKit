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
    (modules + %w[Package.swift .swiftlint.yml scripts/scale] + [PROJECT, SCHEME, POLICY]).each do |path|
      destination = File.join(@fixture, path)
      FileUtils.mkdir_p(File.dirname(destination))
      FileUtils.cp_r(File.join(ROOT, path), destination)
    end
  end

  def teardown
    FileUtils.remove_entry(@fixture)
  end

  def test_accepts_a_new_private_peer_and_ignores_non_import_syntax
    add_peer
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
    add_peer
    # Keep this peer on both build graphs, and explicitly list its name as an allowed
    # import without adding an edge. Swift may find its compiled module on disk.
    edit(POLICY) do |text|
      policy = JSON.parse(text)
      policy.fetch('UndoKitPersistence').fetch('imports') << 'UndoKitPeer'
      JSON.generate(policy)
    end
    write('UndoKitPersistence/Probe.swift', <<~SWIFT)
      #if os(iOS) && canImport(UndoKitPeer)
      import struct UndoKitPeer.Helper
      #elseif os(macOS)
      internal import UndoKit
      #else
      import UIKit
      #endif
    SWIFT
    check_fails(
      'UndoKitPersistence/Probe.swift:2: UndoKitPersistence may not import UndoKitPeer',
      'UndoKitPersistence/Probe.swift:4: UndoKitPersistence may not import UndoKit',
      'UndoKitPersistence/Probe.swift:6: UndoKitPersistence may not import UIKit'
    )
  end

  def test_rejects_an_unapproved_swiftpm_dependency
    edit('Package.swift') do |text|
      text.sub('dependencies: ["UndoKit", "ScaleWorkload"]', 'dependencies: ["UndoKit", "ScaleWorkload", "UndoKitPersistence"]')
    end
    check_fails('SwiftPM UndoKitTests: unexpected dependency UndoKitPersistence')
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

  def test_rejects_sources_missing_from_scale_accounting
    add_peer(directory: 'PeerSources')
    check_fails('Scale source accounting omits UndoKitPeer source PeerSources/Helper.swift')
  end

  private

  def add_peer(directory: 'UndoKitPeer')
    FileUtils.mkdir_p(File.join(@fixture, directory))
    write("#{directory}/Helper.swift", "import Foundation\nstruct Helper {}\n")
    edit('Package.swift') do |text|
      text.sub("    targets: [\n", "    targets: [\n        .target(name: \"UndoKitPeer\", path: \"#{directory}\"),\n")
    end
    edit('.swiftlint.yml') { |text| text.sub("included:\n", "included:\n  - #{directory}\n") }
    edit(POLICY) do |text|
      JSON.generate(JSON.parse(text).merge('UndoKitPeer' => { 'imports' => ['Foundation'], 'dependencies' => [] }))
    end
    edit_project do |project, objects|
      project.fetch('targets') << 'fixturePeer'
      objects.fetch(project.fetch('mainGroup')).fetch('children') << 'fixturePeerGroup'
      objects['fixturePeerGroup'] = {
        'isa' => 'PBXFileSystemSynchronizedRootGroup', 'sourceTree' => '<group>', 'path' => directory
      }
      objects['fixturePeerSources'] = { 'isa' => 'PBXSourcesBuildPhase', 'files' => [] }
      objects['fixturePeerProduct'] = { 'isa' => 'PBXFileReference', 'path' => 'libUndoKitPeer.a' }
      objects['fixturePeer'] = {
        'isa' => 'PBXNativeTarget', 'name' => 'UndoKitPeer', 'productReference' => 'fixturePeerProduct',
        'productType' => 'com.apple.product-type.library.static', 'buildPhases' => ['fixturePeerSources'],
        'fileSystemSynchronizedGroups' => ['fixturePeerGroup']
      }
    end
  end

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
