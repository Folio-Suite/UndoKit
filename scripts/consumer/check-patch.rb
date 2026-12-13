# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require "json"
require "open3"
require "optparse"
require "rbconfig"
require "tmpdir"
require_relative "public-api-inventory"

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

registry = JSON.parse(File.read(lines))
abort "Use a reviewed release-lines schemaVersion 1" unless registry["schemaVersion"] == 1
matches = registry.fetch("lines").select { |item| item.fetch("branch") == branch }
abort "Expected one reviewed release line for #{branch}" unless matches.size == 1
entry = matches.first
version = entry["publishedVersion"]
line = entry.fetch("line")
abort "Invalid maintenance branch #{branch}" unless line.match?(/\A\d+\.\d+\z/) && branch == "maintenance/#{line}"

runner = File.expand_path("../check-native-consumer.rb", __dir__)
command = [RbConfig.ruby, runner, "--route", "both", "--platform", "both",
           "--configuration", configuration, "--source-root", root]
if entry["state"] == "qualifying" && !version && entry["targetVersion"] == "#{line}.0"
  puts "Verifying #{branch} with the proposed minor inventory"
  exec(*command)
end

abort "No same-line published release for #{branch}" unless %w[supported inactive].include?(entry["state"]) &&
  version && version.match?(/\A\d+\.\d+\.\d+\z/) && version.rpartition(".").first == line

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
