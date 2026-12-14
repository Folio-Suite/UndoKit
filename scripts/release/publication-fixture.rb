#!/usr/bin/env ruby
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'json'
require 'digest'
require 'base64'
require 'open3'

path = ENV.fetch('REMOTE')
data = JSON.parse(File.read(path))
abort unless ARGV.first == 'api'
repo = 'repos/Folio-Suite/UndoKit'
method = ARGV.include?('--method') ? ARGV[ARGV.index('--method') + 1] : 'GET'
row = data['release']
response = case ARGV.last
           when "#{repo}/immutable-releases"
             if ENV['PAUSE_PUBLISHER']
               File.write(ENV.fetch('PAUSE_PUBLISHER'), '')
               300.times do
                 break unless File.exist?(ENV.fetch('PAUSE_PUBLISHER'))
                 sleep 0.05
               end
             end
             {'enabled' => data.fetch('enabled'), 'enforced_by_owner' => false}
           when "#{repo}/releases/latest"
             {'tag_name' => data.fetch('latest'), 'id' => data['latest'] == row&.fetch('tag_name') ? 72 : 55}
           when %r{\A#{repo}/git/matching-refs/tags/([\d.]+)}
             ref = "refs/tags/#{Regexp.last_match(1)}"
             sha, status = Open3.capture2('git', '--git-dir', ENV.fetch('TAG_FIXTURE'), 'rev-parse', '--verify', '-q', ref)
             [status.success? ? [{'ref' => ref, 'object' => {'type' => 'tag', 'sha' => data['tagOverride'] || sha.strip}}] : []]
           when "#{repo}/releases?per_page=100"
             [[], [row].compact]
           when "#{repo}/releases"
             abort unless method == 'POST' && !row
             data['draftsCreated'] += 1
             lost = data['loseDraft']
             data['release'] = JSON.parse(STDIN.read).merge('id' => 72, 'assets' => [])
           when "#{repo}/releases/72/assets?per_page=100"
             [row.fetch('assets')]
           when "#{repo}/releases/72"
             abort unless method == 'PATCH' && row['draft']
             abort if data['failPublish']
             patch = JSON.parse(STDIN.read)
             abort unless patch['draft'] == false && %w[true false].include?(patch['make_latest'])
             data['make_latest'] = patch['make_latest']
             data['promotions'] = data.fetch('promotions', 0) + 1
             lost = data['losePublication']
             data['latest'] = row['tag_name'] if data['make_latest'] == 'true'
             row.merge!('draft' => false, 'immutable' => true,
                        'html_url' => "https://github.com/Folio-Suite/UndoKit/releases/tag/#{row['tag_name']}")
           when %r{\Ahttps://uploads\.github\.com/#{repo}/releases/72/assets\?name=(.+)\z}
             name = Regexp.last_match(1)
             abort unless method == 'POST' && row['draft'] && ARGV.include?('Content-Type: application/octet-stream')
             abort if data['failUpload'] == name || data['uploads'].include?(name)
             bytes = STDIN.binmode.read
             abort unless ARGV.include?("Content-Length: #{bytes.bytesize}")
             data['uploads'] << name
             if data['changeAttempt'] && data['uploads'].size == 5
               snapshot = ENV.fetch('UNDOKIT_PREFLIGHT_FIXTURE')
               ci = JSON.parse(File.read(snapshot))
               ci['ci']['runAttempt'] += 1
               File.write(snapshot, JSON.generate(ci))
             end
             id = data['uploads'].size
             (data['bytes'] ||= {})[id.to_s] = Base64.strict_encode64(bytes)
             row['assets'] << {'name' => name, 'id' => id, 'state' => 'uploaded',
                               'digest' => "sha256:#{Digest::SHA256.hexdigest(bytes)}"}
             lost = data['loseUpload'] == name
             row['assets'].last
           when %r{\A#{repo}/releases/assets/(\d+)\z}
             abort unless ARGV.include?('Accept: application/octet-stream')
             id = Regexp.last_match(1)
             STDOUT.binmode.write(Base64.strict_decode64(data['bytes'].fetch(id)))
             if data['replaceDuringDownload'] && id == '5' &&
                File.exist?(File.join(ENV.fetch('TAG_FIXTURE'), 'refs/tags', row['tag_name']))
               row['assets'].first['id'] = 91
               File.write(path, JSON.generate(data))
             end
             exit
           else
             abort
           end
File.write(path, JSON.generate(data)) unless method == 'GET'
abort 'timeout' if lost
puts JSON.generate(response)
