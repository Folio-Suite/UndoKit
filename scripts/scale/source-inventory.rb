# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'digest'

module ScaleSourceInventory
  def self.hashes(root, runner_files)
    # Include the hidden model selector without picking up Finder metadata.
    framework = Dir.glob(File.join(root, '{UndoKit,UndoKitPersistence}/**/{*,.xccurrentversion}'))
    inputs = framework + [File.join(root, 'Package.swift'), __FILE__] + runner_files
    inputs.uniq.sort.select { |path| File.file?(path) }.to_h do |path|
      [path.delete_prefix(root + '/'), Digest::SHA256.file(path).hexdigest]
    end
  end
end
