#!/usr/bin/env ruby
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require_relative 'toolchain'

abort 'Usage: ruby scripts/check-toolchain.rb [--github]' unless ARGV.empty? || ARGV == ['--github']
hosted = ARGV == ['--github']
latest = UndoKitToolchain.latest_installed
if hosted
  abort 'No production Xcode found under /Applications' unless latest
  ENV['DEVELOPER_DIR'] = latest.last
end

begin
  version, build, = UndoKitToolchain.current!
  UndoKitToolchain.check_selected!(version, build, latest, hosted: hosted)
rescue ArgumentError => error
  abort error.message
end
File.open(ENV.fetch('GITHUB_ENV'), 'a') { |file| file.puts "DEVELOPER_DIR=#{latest.last}" } if hosted
