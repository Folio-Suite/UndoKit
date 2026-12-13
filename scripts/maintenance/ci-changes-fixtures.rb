#!/usr/bin/env ruby
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'fileutils'
require 'json'
require 'open3'
require 'rbconfig'
require 'tmpdir'

REPOSITORY = File.expand_path('../..', __dir__)
CLASSIFIER = File.join(__dir__, 'ci-changes.rb')

def git(root, *arguments)
  output, status = Open3.capture2e('git', '-C', root, *arguments)
  abort "git #{arguments.join(' ')} failed: #{output}" unless status.success?
  output.strip
end

def commit(root, message)
  git(root, 'add', '-A')
  git(root, '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'commit', '-m', message)
  git(root, 'rev-parse', 'HEAD')
end

def result(root, event, base, head)
  output, status = Open3.capture2e(RbConfig.ruby, CLASSIFIER, '--root', root, '--event', event,
                                  '--base', base, '--head', head)
  abort "classifier failed (#{status.exitstatus}): #{output}" unless status.success?
  JSON.parse(output)
end

def result_with_args(root, *arguments)
  output, status = Open3.capture2e(RbConfig.ruby, CLASSIFIER, '--root', root, *arguments)
  abort "classifier failed (#{status.exitstatus}): #{output}" unless status.success?
  JSON.parse(output)
end

def result_with_failing_git_show(root, base, head, temporary_root)
  git_path, status = Open3.capture2e('which', 'git')
  abort "could not locate git for fixture wrapper: #{git_path}" unless status.success?
  wrapper_directory = File.join(temporary_root, 'failing-git-bin')
  FileUtils.mkdir_p(wrapper_directory)
  wrapper = File.join(wrapper_directory, 'git')
  File.write(wrapper, "#!/bin/sh\nif [ \"$3\" = show ]; then exit 1; fi\nexec #{git_path.strip} \"$@\"\n")
  FileUtils.chmod(0o755, wrapper)
  environment = { 'PATH' => [wrapper_directory, ENV.fetch('PATH')].join(File::PATH_SEPARATOR) }
  output, command_status = Open3.capture2e(environment, RbConfig.ruby, CLASSIFIER, '--root', root,
                                           '--event', 'pull_request', '--base', base, '--head', head)
  abort "classifier failed (#{command_status.exitstatus}): #{output}" unless command_status.success?
  JSON.parse(output)
end

def expect(name, actual, mode, checks, rule, paths = nil)
  unless actual.fetch('mode') == mode && actual.fetch('checks') == checks && actual.fetch('rule') == rule &&
         (paths.nil? || actual.fetch('changed_paths') == paths.sort)
    abort "#{name}: expected #{[mode, checks, rule].inspect}, got #{actual.inspect}"
  end
  puts "PASS #{name}: #{rule} selected #{checks.join(', ')}"
end

Dir.mktmpdir('undokit-ci-changes-') do |temporary_root|
  root = File.join(temporary_root, 'repo')
  FileUtils.mkdir_p(root)
  git(root, 'init', '-q')
  git(root, 'config', 'commit.gpgsign', 'false')
  File.write(File.join(root, 'README.md'), "# Base\n")
  base = commit(root, 'base')

  prose_start = base
  File.write(File.join(root, 'CONTEXT.md'), "# Glossary\n")
  FileUtils.mkdir_p(File.join(root, 'docs/adr'))
  File.write(File.join(root, 'docs/README.md'), "# Guides\n")
  File.write(File.join(root, 'docs/adr/0010-private-module-ownership.md'), "# Decision\n")
  prose_head = commit(root, 'plain prose')
  expect('PR #128 three Markdown paths', result(root, 'pull_request', prose_start, prose_head),
         'focused', ['prose'], 'plain-prose')

  multi_start = prose_head
  File.write(File.join(root, 'docs/README.md'), "# Guides updated\n")
  middle = commit(root, 'first push commit')
  File.write(File.join(root, 'CONTEXT.md'), "# Glossary updated\n")
  multi_head = commit(root, 'second push commit')
  expect('complete multi-commit push range', result(root, 'push', multi_start, multi_head),
         'focused', ['prose'], 'plain-prose', %w[CONTEXT.md docs/README.md])

  mixed_start = multi_head
  FileUtils.mkdir_p(File.join(root, 'UndoKit'))
  File.write(File.join(root, 'UndoKit/Changed.swift'), "struct Changed {}\n")
  mixed_head = commit(root, 'mixed prose and code')
  expect('mixed code and prose', result(root, 'pull_request', mixed_start, mixed_head),
         'full', ['full'], 'mixed-or-uncertain')

  rename_start = mixed_head
  git(root, 'mv', 'UndoKit/Changed.swift', 'docs/Changed.md')
  rename_head = commit(root, 'code renamed to prose')
  expect('code renamed to prose', result(root, 'pull_request', rename_start, rename_head),
         'full', ['full'], 'mixed-or-uncertain')

  deletion_start = rename_head
  git(root, 'rm', 'docs/Changed.md')
  deletion_head = commit(root, 'delete documentation')
  expect('deletion inspects old path', result(root, 'pull_request', deletion_start, deletion_head),
         'focused', ['prose'], 'plain-prose')

  checksum_start = deletion_head
  FileUtils.mkdir_p(File.join(root, 'docs/imported-design'))
  File.write(File.join(root, 'docs/imported-design/preservation-checksums.json'), "{}\n")
  checksum_head = commit(root, 'change imported design checksum')
  expect('actual imported checksum input', result(root, 'pull_request', checksum_start, checksum_head),
         'full', ['full'], 'release-inputs')

  unknown_start = checksum_head
  File.write(File.join(root, 'mystery.dat'), 'unknown')
  unknown_head = commit(root, 'unknown path')
  expect('unknown path', result(root, 'pull_request', unknown_start, unknown_head),
         'full', ['full'], 'mixed-or-uncertain')

  unknown_markdown_start = unknown_head
  File.write(File.join(root, 'unreviewed.md'), "# Unknown documentation path\n")
  unknown_markdown_head = commit(root, 'unknown markdown path')
  expect('unknown Markdown path', result(root, 'pull_request', unknown_markdown_start, unknown_markdown_head),
         'full', ['full'], 'mixed-or-uncertain')

  docc_start = unknown_markdown_head
  FileUtils.mkdir_p(File.join(root, 'UndoKit/UndoKit.docc'))
  File.write(File.join(root, 'UndoKit/UndoKit.docc/Guide.md'), "# Guide\n")
  docc_head = commit(root, 'DocC guide')
  expect('DocC guide', result(root, 'pull_request', docc_start, docc_head),
         'focused', %w[prose docc], 'docc-documentation')

  examples_start = docc_head
  File.write(File.join(root, 'docs/getting-started.md'), "```swift\nlet x = 1\n```\n")
  examples_head = commit(root, 'executable guide example')
  expect('executable guide example', result(root, 'pull_request', examples_start, examples_head),
         'focused', %w[prose guide-examples], 'guide-example')
  expect('failed expected Markdown blob read',
         result_with_failing_git_show(root, examples_start, examples_head, temporary_root),
         'full', ['full'], 'untrusted-range')

  output, status = Open3.capture2e(RbConfig.ruby, CLASSIFIER, '--root', root, '--event', 'pull_request',
                                  '--base', examples_start, '--head', examples_head, '--release-candidate')
  abort "release candidate classifier failed: #{output}" unless status.success? &&
    JSON.parse(output).dig('mode') == 'full' && JSON.parse(output).dig('rule') == 'release-candidate'
  puts 'PASS release candidate: release-candidate selected full'

  new_branch = result(root, 'push', '0' * 40, examples_head)
  expect('new branch', new_branch, 'full', ['full'], 'untrusted-range')
  incomplete = result(root, 'push', 'f' * 40, examples_head)
  expect('incomplete history', incomplete, 'full', ['full'], 'untrusted-range')
  no_changes = result(root, 'push', examples_head, examples_head)
  expect('empty change set', no_changes, 'full', ['full'], 'untrusted-range')
  expect('abbreviated SHA', result(root, 'push', examples_start[0, 7], examples_head),
         'full', ['full'], 'untrusted-range')
  expect('missing endpoint', result_with_args(root, '--event', 'push', '--base', examples_start),
         'full', ['full'], 'untrusted-range')

  invalid_content_start = examples_head
  File.binwrite(File.join(root, 'docs/invalid-encoding.md'), "# bad \xFF\n".b)
  invalid_content_head = commit(root, 'invalid UTF-8 Markdown')
  expect('invalid UTF-8 Markdown blob', result(root, 'pull_request', invalid_content_start, invalid_content_head),
         'full', ['full'], 'untrusted-range')

  invalid_path_start = invalid_content_head
  blob, blob_status = Open3.capture2e('git', '-C', root, 'hash-object', '-w', '--stdin',
                                     stdin_data: "# invalid path\n")
  abort "could not create invalid-path fixture blob: #{blob}" unless blob_status.success?
  tree_input = "100644 blob #{blob.strip}\tinvalid-\xFF.md\0".b
  tree, tree_status = Open3.capture2e('git', '-C', root, 'mktree', '-z', stdin_data: tree_input)
  abort "could not create invalid-path fixture tree: #{tree}" unless tree_status.success?
  invalid_path_head, commit_status = Open3.capture2e('git', '-C', root, 'commit-tree', tree.strip,
                                                      '-p', invalid_path_start, stdin_data: "invalid path\n")
  abort "could not create invalid-path fixture commit: #{invalid_path_head}" unless commit_status.success?
  invalid_path_head = invalid_path_head.strip
  expect('invalid UTF-8 changed path', result(root, 'pull_request', invalid_path_start, invalid_path_head),
         'full', ['full'], 'untrusted-range')
end

Dir.mktmpdir('undokit-ci-ambiguous-merge-base-') do |temporary_root|
  root = File.join(temporary_root, 'repo')
  FileUtils.mkdir_p(root)
  git(root, 'init', '-q')
  git(root, 'config', 'commit.gpgsign', 'false')
  git(root, 'config', 'user.name', 'Fixture')
  git(root, 'config', 'user.email', 'fixture@example.invalid')
  File.write(File.join(root, 'base.txt'), "base\n")
  base = commit(root, 'base')
  git(root, 'checkout', '-q', '-b', 'left')
  File.write(File.join(root, 'left.txt'), "left\n")
  left = commit(root, 'left')
  git(root, 'checkout', '-q', '-b', 'right', base)
  File.write(File.join(root, 'right.txt'), "right\n")
  right = commit(root, 'right')
  tree, = Open3.capture2e('git', '-C', root, 'read-tree', '-m', left, right)
  tree_sha = git(root, 'write-tree')
  left_merge, = Open3.capture2e('git', '-C', root, 'commit-tree', tree_sha, '-p', left, '-p', right,
                                stdin_data: "left merge\n")
  right_merge, = Open3.capture2e('git', '-C', root, 'commit-tree', tree_sha, '-p', right, '-p', left,
                                 stdin_data: "right merge\n")
  left_merge = left_merge.strip
  right_merge = right_merge.strip
  expect('ambiguous merge bases', result(root, 'pull_request', left_merge, right_merge),
         'full', ['full'], 'untrusted-range')
end
