# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'open3'

# Keep signing separate from the candidate checkout. A retry can recognize
# the retained signed object even if the source has since fetched its tag.
class PublicationTag
  class Invalid < StandardError; end

  def initialize(state, version, commit)
    @directory = File.join(state, 'publication.git')
    @version = version
    @ref = "refs/tags/#{version}"
    @commit = commit
    raise Invalid, 'invalid signing directory' if File.symlink?(@directory)
  end

  def sign(source)
    git('init', '--bare', '--quiet', @directory) unless File.directory?(@directory)
    # The process can stop between signing and recording the verified object.
    retained = git('-C', @directory, 'for-each-ref', '--format=%(objectname)', @ref)
    return verify(retained) unless retained.empty?

    git('-C', @directory, 'fetch', '--no-tags', '--quiet', source, @commit)
    git('-C', @directory, 'tag', '-s', '-m', "UndoKit #{@version}", @version, @commit)
    verify(git('-C', @directory, 'rev-parse', '--verify', @ref))
  end

  def verify(oid)
    unless /\A[0-9a-f]{40}\z/ === oid && git('-C', @directory, 'rev-parse', '--verify', @ref) == oid &&
           git('-C', @directory, 'cat-file', 'tag', oid).lines.first(3).map(&:chomp) ==
             ["object #{@commit}", 'type commit', "tag #{@version}"] &&
           git('-C', @directory, 'for-each-ref', '--format=%(contents:subject)', @ref) == "UndoKit #{@version}"
      raise Invalid, 'signed tag differs from the approved version or commit'
    end
    git('-C', @directory, 'verify-tag', oid)
    oid
  end

  def push(oid)
    verify(oid)
    git('-C', @directory, 'push', '--no-follow-tags', 'https://github.com/Folio-Suite/UndoKit.git', "#{oid}:#{@ref}")
  end

  private

  def git(*args)
    output, _, status = Open3.capture3({'GIT_NO_REPLACE_OBJECTS' => '1'}, 'git', *args)
    raise Invalid, "cannot sign, verify or push #{@ref}, inspect the local and public tags" unless status.success?
    output.strip
  end
end
