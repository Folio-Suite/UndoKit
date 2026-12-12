# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require "json"
require "open3"

module PublicAPIInventory
  FIELD_ESCAPES = {"\\" => "\\\\", "\t" => "\\t", "\r" => "\\r", "\n" => "\\n"}.freeze

  def self.render(graphs)
    symbols = graphs.flat_map { |graph| graph.fetch("symbols") }
    paths = symbols.to_h do |symbol|
      components = symbol.fetch("pathComponents")
      extended_module = symbol.dig("swiftExtension", "extendedModule")
      components = [extended_module, *components] if extended_module && extended_module != "UndoKit"
      [symbol.fetch("identifier").fetch("precise"), components.join(".")]
    end

    declarations = symbols.map do |symbol|
      path = paths.fetch(symbol.fetch("identifier").fetch("precise"))
      signature = symbol.fetch("declarationFragments").map { |fragment| fragment.fetch("spelling") }.join
      signature = signature.rstrip.gsub(/[\\\t\r\n]/, FIELD_ESCAPES)
      fields = [path, symbol.fetch("kind").fetch("identifier"), symbol.fetch("accessLevel"), signature]
      fields.concat(metadata(symbol["availability"], "availability"))
      fields.concat(metadata(symbol.dig("swiftExtension", "constraints"), "extension constraints"))
      fields.join("\t")
    end

    relationships = graphs.flat_map { |graph| graph.fetch("relationships") }.map do |relationship|
      source, kind, target = relationship.values_at("source", "kind", "target")
      next if kind == "memberOf" # The symbol path already records membership.

      destination = paths[target] || relationship["targetFallback"] || target
      fields = [paths.fetch(source, source), kind, destination]
      fields.concat(metadata(relationship["swiftConstraints"], "constraints"))
      fields.join("\t")
    end.compact

    (declarations + relationships).uniq.sort.join("\n") + "\n"
  end

  def self.check!(baseline, inventory)
    output, status = Open3.capture2e("diff", "-u", "-L", baseline, "-L", "current public API", File.expand_path(baseline), "-",
                                    stdin_data: inventory)
    return if status.success?

    abort output unless status.exitstatus == 1

    abort "UndoKit public API differs from #{baseline}. Review the declarations and caller impact:\n#{output}"
  end

  def self.metadata(entries, label)
    return [] if entries.nil? || entries.empty?

    values = entries.map { |entry| JSON.generate(sort_keys(entry)) }.sort
    ["#{label}: #{values.join(', ')}"]
  end

  def self.sort_keys(value)
    case value
    when Hash
      value.sort.to_h.transform_values { |entry| sort_keys(entry) }
    when Array
      value.map { |entry| sort_keys(entry) }
    else
      value
    end
  end
  private_class_method :metadata, :sort_keys
end
