# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'fileutils'
require 'minitest/autorun'
require 'tmpdir'
require_relative 'toolchain'

class ToolchainTest < Minitest::Test
  XCODE = "Xcode 27.3\nBuild version 27C47"
  SWIFT = 'Apple Swift version 6.4.4 (swiftlang-6.4.4.3.6 clang-2100.5.3.3)'

  def test_selects_numerically_and_ignores_previews_even_through_aliases
    Dir.mktmpdir do |root|
      install = lambda do |name, version, build|
        app = File.join(root, "Xcode#{name}.app")
        FileUtils.mkdir_p(File.join(app, 'Contents/Developer'))
        File.write(File.join(app, 'Contents/version.plist'), JSON.generate(
          'CFBundleShortVersionString' => version, 'ProductBuildVersion' => build))
        app
      end
      beta = install.call('-beta', '28.0', '28A5999a')
      File.symlink(beta, File.join(root, 'Xcode.app'))
      install.call('_28_RC', '28.0', '28A12')
      install.call('_preview', '29.0', '29A10')
      assert_nil UndoKitToolchain.latest_installed(Dir.glob("#{root}/*.app"))
      install.call('_27.9', '27.9', '27I90')
      stable = install.call('_27.10', '27.10', '27J20a')
      latest = UndoKitToolchain.latest_installed(Dir.glob("#{root}/*.app"))
      assert_equal [[27, 10], '27J20a', File.join(stable, 'Contents/Developer')], latest
      assert_raises(ArgumentError) { UndoKitToolchain.check_selected!('27.9', '27I90', latest) }
      assert_raises(ArgumentError) { UndoKitToolchain.check_selected!('27.10', '27J10', latest) }
      UndoKitToolchain.check_selected!('27.10', '27J20a', latest, hosted: true)
      UndoKitToolchain.check_selected!('28.0', '28A12', latest)
      assert_raises(ArgumentError) { UndoKitToolchain.check_selected!('28.0', '28A12', latest, hosted: true) }
    end
  end

  def test_preserves_build_identity_across_host_and_driver_banners
    identity = UndoKitToolchain.identity!(XCODE, SWIFT)
    assert_equal ['27.3', '27C47', SWIFT], identity
    assert_equal identity, UndoKitToolchain.documentation!(
      'xcode' => XCODE, 'swift' => "swift-driver version: 1.2.3 #{SWIFT}\nTarget: arm64-apple-macosx27.2.0",
      'clang' => "Apple clang version 21.0.0 (clang-2100.5.3.2)\nTarget: arm64-apple-darwin27.2.0")
    refute_equal identity, UndoKitToolchain.identity!(XCODE, SWIFT.sub('3.6 ', '3.7 '))
    assert_equal '27A266a', UndoKitToolchain.identity!("Xcode 27.0\nBuild version 27A266a", SWIFT)[1]
  end

  def test_rejects_preview_labels_and_incomplete_or_conflicting_output
    ["Xcode 28.0 beta\nBuild version 28A111", 'Xcode 27.3', "#{XCODE}\nBuild version 27C48"].each do |output|
      assert_raises(ArgumentError) { UndoKitToolchain.identity!(output, SWIFT) }
    end
    ['Apple Swift version 6.4.4', SWIFT.sub('6.4.4', '5.9'), "#{SWIFT}\n#{SWIFT}"].each do |output|
      assert_raises(ArgumentError) { UndoKitToolchain.identity!(XCODE, output) }
    end
    assert_raises(ArgumentError) do
      UndoKitToolchain.documentation!('xcode' => XCODE, 'swift' => SWIFT, 'clang' => 'Apple clang')
    end
  end
end
