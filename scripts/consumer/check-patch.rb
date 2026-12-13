# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require "json"
require "open3"
require "optparse"
require "rbconfig"
require "tmpdir"
require_relative "public-api-inventory"
require_relative "../maintenance/release-lines"

root = branch = lines = configuration = nil
parser = OptionParser.new do |options|
  options.banner = "Usage: ruby scripts/consumer/check-patch.rb --root PATH --branch maintenance/X.Y --lines PATH --configuration Debug|Release"
  options.on("--root PATH") { |path| root = File.expand_path(path) }
  options.on("--branch NAME") { |name| branch = name }
  options.on("--lines PATH") { |path| lines = path }
  options.on("--configuration NAME", %w[Debug Release]) { |name| configuration = name }
end
parser.parse!
abort parser.to_s unless root && branch && lines && configuration && ARGV.empty?

begin
  registry = ReleaseLines::Snapshot.new(JSON.parse(File.read(lines)))
rescue ReleaseLines::Invalid, JSON::ParserError => error
  abort "Invalid release registry: #{error.message}"
end
entry = registry.lines.values.find { |item| item["branch"] == branch && branch != "main" }
abort "Expected one reviewed release line for #{branch}" unless entry

runner = File.expand_path("../check-native-consumer.rb", __dir__)
command = [RbConfig.ruby, runner, "--route", "both", "--platform", "both",
           "--configuration", configuration, "--source-root", root]
if entry["state"] == "qualifying"
  puts "Verifying #{branch} with the proposed minor inventory"
  exec(*command)
end

version = entry.fetch("publishedVersion")
git = ["git", "--no-replace-objects", "-C", root]
tag = "refs/tags/#{version}"
type, status = Open3.capture2e(*git, "cat-file", "-t", tag)
abort "Fetch the published annotated tag #{version}" unless status.success? && type.strip == "tag"

Dir.mktmpdir("undokit-patch-") do |baseline|
  %w[macos ios-simulator package-debug].each do |name|
    path = "docs/maintenance/api-baseline/#{name}.tsv"
    inventory, _error, status = Open3.capture3(*git, "cat-file", "blob", "#{tag}:#{path}")
    abort "Fetch the published #{version} tag with #{path}" unless status.success? && !inventory.empty?
    trusted = File.join(baseline, "#{name}.tsv")
    File.write(trusted, inventory)
    PublicAPIInventory.check!(trusted, File.read(File.join(root, path)))
  end

  puts "Verifying #{branch} against #{version} in #{configuration}"
  abort "Patch consumers failed" unless system(*command, "--api-baseline", baseline)
end
