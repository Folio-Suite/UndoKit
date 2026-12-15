#!/usr/bin/env ruby
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'json'
require 'open3'
require 'optparse'

OPTIONS = { root: Dir.pwd, release_candidate: false }
OptionParser.new do |parser|
  parser.banner = 'Usage: ruby scripts/maintenance/ci-changes.rb --event pull_request|push --base SHA --head SHA [--root PATH] [--release-candidate]'
  parser.on('--event EVENT', %w[pull_request push], 'GitHub event whose change range is being classified') { |value| OPTIONS[:event] = value }
  parser.on('--base SHA', 'Current PR base or push before SHA') { |value| OPTIONS[:base] = value }
  parser.on('--head SHA', 'PR head or push after SHA') { |value| OPTIONS[:head] = value }
  parser.on('--root PATH', 'Repository root (defaults to current directory)') { |value| OPTIONS[:root] = File.expand_path(value) }
  parser.on('--release-candidate', 'Force full checks for release candidates') { OPTIONS[:release_candidate] = true }
end.parse!

def git(root, *arguments)
  Open3.capture2e('git', '-C', root, *arguments)
rescue Errno::ENOENT
  ['', nil]
end

def answer(mode, checks, rule, paths = [])
  puts JSON.pretty_generate('mode' => mode, 'checks' => checks, 'rule' => rule, 'changed_paths' => paths.uniq.sort)
end

def full(rule, paths = [])
  answer('full', ['full'], rule, paths)
end

# GitHub account IDs for ctwelve and pilcrow-pennyproof[bot]. A fork, an
# external author or an update from another account always gets full CI.
INTERNAL = [2736774, 368341868].freeze
REPOSITORY = 1410872205

def internal_pr?(event, base, head)
  pr = event.fetch('pull_request')
  INTERNAL.include?(pr.dig('user', 'id')) && INTERNAL.include?(event.dig('sender', 'id')) &&
    pr.dig('base', 'repo', 'id') == REPOSITORY && pr.dig('head', 'repo', 'id') == REPOSITORY &&
    pr.dig('base', 'sha') == base && pr.dig('head', 'sha') == head
rescue KeyError, TypeError
  false
end

def development_path?(path)
  return false if path.include?('.docc/')
  return true if path.match?(%r{\A\.github/maintenance/\d+\.\d+/[1-9]\d*\.json\z})

  path.start_with?('UndoKit/', 'UndoKitPersistence/', 'UndoKitDraftJournals/', 'UndoKitDraftJournalsTests/',
                   'UndoKitHistoryIntegrity/', 'UndoKitHistoryIntegrityTests/',
                   'UndoKitTests/', 'UndoKitPersistenceTests/', 'Examples/') &&
    path.end_with?('.swift')
end

root = File.expand_path(OPTIONS.fetch(:root))
unless OPTIONS[:event] && OPTIONS[:base] && OPTIONS[:head] && File.directory?(root)
  full('untrusted-range')
  exit 0
end

base = OPTIONS[:base]
head = OPTIONS[:head]
unless [base, head].all? { |revision| revision.match?(/\A(?:[0-9a-fA-F]{40}|[0-9a-fA-F]{64})\z/) }
  full('untrusted-range')
  exit 0
end
if OPTIONS[:release_candidate]
  answer('full', %w[full docc guide-examples], 'release-candidate')
  exit 0
end
if base.match?(/\A0+\z/) || head.match?(/\A0+\z/)
  full('untrusted-range')
  exit 0
end

shallow, shallow_status = git(root, 'rev-parse', '--is-shallow-repository')
unless shallow_status && shallow_status.success? && shallow.strip == 'false'
  full('untrusted-range')
  exit 0
end
%w[base head].each do |name|
  revision = name == 'base' ? base : head
  _output, status = git(root, 'cat-file', '-e', "#{revision}^{commit}")
  unless status && status.success?
    full('untrusted-range')
    exit 0
  end
end

if OPTIONS[:event] == 'pull_request'
  merge_bases, status = git(root, 'merge-base', '--all', base, head)
  bases = merge_bases.lines.map(&:strip).reject(&:empty?)
  unless status && status.success? && bases.length == 1
    full('untrusted-range')
    exit 0
  end
  diff_base = bases.first
else
  diff_base = base
end

raw, status = git(root, 'diff', '--find-renames', '--name-status', '-z', diff_base, head)
unless status && status.success?
  full('untrusted-range')
  exit 0
end
raw.force_encoding(Encoding::UTF_8)
unless raw.valid_encoding?
  full('untrusted-range')
  exit 0
end
tokens = raw.split("\0")
paths = []
path_revisions = Hash.new { |hash, path| hash[path] = [] }
until tokens.empty?
  status_code = tokens.shift
  if status_code.start_with?('R', 'C')
    old_path = tokens.shift
    new_path = tokens.shift
    unless old_path && new_path && [old_path, new_path].all? { |path| path.valid_encoding? }
      full('untrusted-range')
      exit 0
    end
    paths.concat([old_path, new_path])
    path_revisions[old_path] << diff_base
    path_revisions[new_path] << head
  else
    path = tokens.shift
    unless path && path.valid_encoding?
      full('untrusted-range')
      exit 0
    end
    paths << path
    case status_code
    when 'A'
      path_revisions[path] << head
    when 'D'
      path_revisions[path] << diff_base
    when 'M', 'T'
      path_revisions[path].concat([diff_base, head])
    else
      full('untrusted-range')
      exit 0
    end
  end
end
if paths.empty?
  full('untrusted-range')
  exit 0
end

if %w[.github/workflows/ci.yml scripts/maintenance/ci-changes.rb scripts/maintenance/ci-changes-fixtures.rb].any? { |path| paths.include?(path) }
  full('ci-policy')
  exit 0
end

release_inputs = paths.any? do |path|
  path.start_with?('docs/imported-design/', 'docs/maintenance/', 'scripts/', 'Release/',
                   '.github/workflows/', '.github/repository/', 'UndoKit.xcodeproj/') ||
    path.match?(%r{\Adocs/(?:release-[^/]+|(?:signing-identity|binary-distribution|documentation-site|support)\.md)\z}) ||
    path == 'Project.xcconfig' || File.basename(path).match?(/\APackage(?:\.resolved|(?:@[^\/]+)?\.swift)\z/)
end
if release_inputs
  full('release-inputs')
  exit 0
end

hosted = ENV.key?('UNDOKIT_PR_EVENT')
if hosted
  event = JSON.parse(File.read(ENV.fetch('UNDOKIT_PR_EVENT')))
  unless OPTIONS[:event] == 'pull_request' && internal_pr?(event, base, head)
    full('external-contribution', paths)
    exit 0
  end
  if paths.all? { |path| development_path?(path) }
    answer('local', [], 'local-qa', paths)
    exit 0
  end
end

docc = paths.any? { |path| path.start_with?('UndoKit/UndoKit.docc/') }
markdown_paths = paths.select { |path| path.end_with?('.md') }
docc_images = paths.select { |path| path.start_with?('UndoKit/UndoKit.docc/Resources/') && path.end_with?('.svg') }
non_markdown = paths - markdown_paths - docc_images
non_markdown.reject! { |path| development_path?(path) } if hosted
known_markdown = markdown_paths.all? do |path|
  %w[README.md CONTEXT.md].include?(path) || path.start_with?('docs/', 'UndoKit/UndoKit.docc/')
end
unless non_markdown.empty? && known_markdown
  full('mixed-or-uncertain', paths)
  exit 0
end

if markdown_paths.empty? && !docc
  full('mixed-or-uncertain', paths)
  exit 0
end

# Read every expected Markdown blob so deleted examples and renames cannot hide
# executable code. A failed read or invalid UTF-8 means the comparison is unsafe.
markdown_contents = {}
markdown_paths.each do |path|
  path_revisions.fetch(path, []).uniq.each do |revision|
    content, blob_status = git(root, 'show', "#{revision}:#{path}")
    unless blob_status && blob_status.success?
      full('untrusted-range', paths)
      exit 0
    end
    content.force_encoding(Encoding::UTF_8)
    unless content.valid_encoding?
      full('untrusted-range', paths)
      exit 0
    end
    markdown_contents[[revision, path]] = content
  end
end
if hosted
  answer('focused', ['prose'], 'local-documentation', paths)
  exit 0
end

has_guide_example = markdown_paths.any? do |path|
  path_revisions.fetch(path, []).uniq.any? do |revision|
    markdown_contents.fetch([revision, path]).match?(/^\s*```(?:swift|swiftui|objective-c|objc)\b/i)
  end
end
checks = ['prose']
checks << 'docc' if docc
checks << 'guide-examples' if has_guide_example
rule = if docc && has_guide_example
         'docc-and-guide-example'
       elsif docc
         'docc-documentation'
       elsif has_guide_example
         'guide-example'
       else
         'plain-prose'
       end
answer('focused', checks, rule, paths)
