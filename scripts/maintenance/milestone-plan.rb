# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

module MilestonePlan
  # Check the reviewed plan against a snapshot including closed milestones.
  def self.open_targets(config, existing)
    unless config.fetch('schemaVersion') == 1 && config.fetch('preserveClosed') == true
      raise ArgumentError, 'Use milestone schema 1 and preserve closed releases.'
    end

    planned = config.fetch('milestones').select { |entry| entry.fetch('state') == 'open' }
    closed = existing.select { |entry| entry.fetch('state') == 'closed' }.map { |entry| entry.fetch('title') }
    conflicts = planned.map { |entry| entry.fetch('title') } & closed
    unless conflicts.empty?
      raise ArgumentError, "Correct the release plan. These milestones are already closed: #{conflicts.join(', ')}"
    end

    planned
  end
end
