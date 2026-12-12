#!/usr/bin/env ruby
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'open3'

{
  %w[xcodebuild -version] => /\AXcode 27\.2\nBuild version 27B52\s*\z/,
  %w[xcrun swift --version] => /Apple Swift version 6\.4\.2 \(swiftlang-6\.4\.2\.1\.9 clang-2100\.4\.1\.1\)/
}.each do |command, expected|
  output, status = Open3.capture2e(*command)
  puts output
  abort "Expected Xcode 27.2 (27B52) and Apple Swift 6.4.2: #{command.join(' ')}" unless status.success? && expected.match?(output)
end
