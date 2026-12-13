# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'digest'
require 'json'
require 'open3'

# Build public text from verified identities only. Never copy release notes,
# review packets, private evidence references or arbitrary qualification text.
class ReleaseApprovalEntry
  class Invalid < StandardError; end

  def initialize(state, plan, decision)
    issue = plan['issue']
    raise Invalid, 'review the destination issue before requesting an entry' unless issue

    @endpoint = "repos/Folio-Suite/UndoKit/issues/#{issue}/comments"
    @marker = "<!-- UndoKit approval #{decision.fetch('recordSHA256')} -->"
    @intent = File.join(state, "approval-post-#{decision.fetch('recordSHA256')}")
    @body = [
      "### Approved for publication · UndoKit #{plan.fetch('releaseVersion')} (#{plan.fetch('frameworkBuildNumber')})",
      '', "The maintainer approved this candidate, its qualification results and recorded limitations on #{decision.dig('record', 'decidedAtUTC')}.",
      '', "Tag `#{plan.fetch('tag')}` at `#{plan.fetch('sourceCommit')}`. Mark as Latest: #{plan.fetch('latest') ? 'yes' : 'no'}.",
      '', "Candidate ID `#{plan.fetch('candidateID')}`",
      '', "Inventory SHA-256 `#{plan.fetch('inventorySHA256')}`",
      '', '| Approved file | SHA-256 |', '| --- | --- |',
      *plan.fetch('assets').map { |name, sha| "| `#{name}` | `#{sha}` |" }, '', @marker
    ].join("\n")
  end

  def preview
    {'body' => @body, 'entrySHA256' => Digest::SHA256.hexdigest(@body), 'endpoint' => @endpoint}
  end

  def post(confirmed)
    raise Invalid, 'review and explicitly confirm the exact public entry' unless confirmed == preview.fetch('entrySHA256')

    account = github('user')
    raise Invalid, 'use the authorized maintainer account for the approval entry' unless account['id'] == 2736774

    pages = github('--paginate', '--slurp', "#{@endpoint}?per_page=100")
    unless pages.is_a?(Array) && !pages.empty? && pages.all? { |page| page.is_a?(Array) }
      raise Invalid, 'cannot verify the existing approval entries'
    end
    matches = pages.flatten(1).select { |comment| comment.fetch('body').include?(@marker) }
    raise Invalid, 'ambiguous approval entries' if matches.size > 1

    # A timeout can follow a successful write. Never send a second POST while
    # the first is unresolved, even if the list endpoint is temporarily stale.
    comment = matches.first || post_once
    unless comment['body'] == @body && comment.dig('user', 'id') == account['id'] && comment.fetch('id').is_a?(Integer)
      raise Invalid, 'approval entry differs from the authorized comment'
    end
    {'commentID' => comment.fetch('id'), 'entrySHA256' => confirmed}
  end

  private

  def post_once
    File.open(@intent, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |file|
      file.write(preview.fetch('entrySHA256'))
      file.fsync
    end
    github('--method', 'POST', '--input', '-', @endpoint, input: JSON.generate('body' => @body))
  rescue Errno::EEXIST
    raise Invalid, 'earlier post unresolved, inspect the issue before retrying'
  end

  def github(*args, input: '')
    output, _, status = Open3.capture3({'GH_DEBUG' => nil, 'GH_PROMPT_DISABLED' => '1'},
                                      'gh', 'api', '--hostname', 'github.com', *args, stdin_data: input)
    raise Invalid, 'GitHub request failed, check the issue before retrying' unless status.success?

    JSON.parse(output)
  end
end
