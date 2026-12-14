# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'digest'
require 'json'

module ScaleSourceInventory
  def self.hashes(root, runner_files)
    # Include the hidden model selector without picking up Finder metadata.
    policy = File.join(root, 'scripts/modules/policy.json')
    modules = JSON.parse(File.read(policy)).keys.reject { |name| name.end_with?('Tests') }
    framework = modules.flat_map { |name| Dir.glob(File.join(root, name, '**/{*,.xccurrentversion}')) }
    inputs = framework + [policy, File.join(root, 'Package.swift'), __FILE__] + runner_files
    inputs.uniq.sort.select { |path| File.file?(path) }.to_h do |path|
      [path.delete_prefix(root + '/'), Digest::SHA256.file(path).hexdigest]
    end
  end
end
