# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'json'
require 'open3'
require 'digest'

class PublicationRemote
  class Invalid < StandardError; end
  REPOSITORY = 'repos/Folio-Suite/UndoKit'.freeze

  def immutable!
    policy = api('immutable-releases')
    raise Invalid, 'enable and verify immutable releases before publication' unless policy['enabled'] == true
  end

  def release(version)
    rows = pages('releases?per_page=100')
    matches = rows.select { |row| row.fetch('tag_name') == version }
    if matches.size > 1 || (rows - matches).any? { |row| row.fetch('draft') }
      raise Invalid, 'unexpected or competing release draft'
    end
    matches.first
  end

  def create(fields)
    api('releases', 'POST', fields)
  end

  def latest
    api('releases/latest')
  end

  def tag(version)
    ref = "refs/tags/#{version}"
    rows = pages("git/matching-refs/tags/#{version}?per_page=100").select { |row| row.fetch('ref') == ref }
    return if rows.empty?

    object = rows.first.fetch('object')
    unless rows.size == 1 && object['type'] == 'tag' && /\A[0-9a-f]{40}\z/ === object['sha']
      raise Invalid, "unexpected public tag #{version}"
    end
    object.fetch('sha')
  end

  def publish(id, latest, verified:)
    raise Invalid, 'draft assets changed before publication' unless verified == asset_identities(id)

    api("releases/#{id}", 'PATCH', 'draft' => false, 'make_latest' => latest.to_s)
  end

  def upload(id, name, path, digest)
    bytes = File.binread(path)
    raise Invalid, "changed local asset #{name}" unless Digest::SHA256.hexdigest(bytes) == digest

    url = "https://uploads.github.com/#{REPOSITORY}/releases/#{id}/assets?name=#{name}"
    # gh cannot infer Content-Length from a pipe. Send the exact bytes we hashed.
    request('--method', 'POST', '-H', 'Content-Type: application/octet-stream',
            '-H', "Content-Length: #{bytes.bytesize}", '--input', '-', url, input: bytes)
  end

  def verify_assets(id, approved)
    verified = {}
    before = asset_identities(id)
    before.each do |asset|
      name = asset.fetch('name')
      sha = approved[name]
      unless sha && !verified.key?(name) && asset['state'] == 'uploaded' && asset['digest'] == "sha256:#{sha}"
        raise Invalid, 'unexpected, duplicate, incomplete or changed release asset'
      end

      asset_id = asset.fetch('id')
      raise Invalid, 'invalid asset identifier' unless asset_id.is_a?(Integer) && asset_id.positive?

      bytes = request('-H', 'Accept: application/octet-stream', "#{REPOSITORY}/releases/assets/#{asset_id}")
      raise Invalid, "downloaded bytes differ for #{name}" unless Digest::SHA256.hexdigest(bytes) == sha

      verified[name] = sha
    end
    raise Invalid, 'asset inventory changed during download' unless before == asset_identities(id)

    [verified, before]
  end

  private

  def asset_identities(id)
    pages("releases/#{id}/assets?per_page=100").map do |asset|
      asset.slice('id', 'name', 'state', 'digest')
    end.sort_by { |asset| asset.fetch('name') }
  end

  def pages(path)
    pages = JSON.parse(request('--paginate', '--slurp', "#{REPOSITORY}/#{path}"))
    unless pages.is_a?(Array) && !pages.empty? && pages.all? { |page| page.is_a?(Array) }
      raise Invalid, 'incomplete GitHub listing'
    end
    pages.flatten(1)
  end

  def api(path, method = 'GET', body = nil)
    flags = body ? ['--input', '-'] : []
    JSON.parse(request('--method', method, *flags, "#{REPOSITORY}/#{path}", input: body ? JSON.generate(body) : ''))
  end

  def request(*args, input: '')
    out, _, status = Open3.capture3({'GH_DEBUG' => nil, 'GH_PROMPT_DISABLED' => '1'},
                                    'gh', 'api', '--hostname', 'github.com', *args, stdin_data: input, binmode: true)
    raise Invalid, "GitHub request failed for #{args.last}" unless status.success?

    out
  end
end
