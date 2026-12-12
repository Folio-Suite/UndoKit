# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require "minitest/autorun"
require "tempfile"
require_relative "public-api-inventory"

class PublicAPIInventoryTest < Minitest::Test
  DECLARATION = "HistorySession.undo()\tswift.method\tpublic\tfunc undo() async -> HistorySubmissionResult\n".freeze

  def graph(signature)
    {
      "symbols" => [{
        "identifier" => {"precise" => "test.undo"},
        "kind" => {"identifier" => "swift.method"},
        "pathComponents" => ["HistorySession", "undo()"],
        "accessLevel" => "public",
        "declarationFragments" => [{"kind" => "text", "spelling" => signature}]
      }],
      "relationships" => []
    }
  end

  def test_inventory_lists_the_client_declaration
    assert_equal DECLARATION, PublicAPIInventory.render([graph("func undo() async -> HistorySubmissionResult")])
  end

  def test_inventory_normalizes_nested_metadata_and_keeps_a_declaration_on_one_line
    first = graph("func undo() async\n -> HistorySubmissionResult\n")
    second = graph("func undo() async\n -> HistorySubmissionResult\n")
    first.fetch("symbols").first["availability"] = [{"domain" => "macOS", "introduced" => {"major" => 14, "minor" => 0}}]
    second.fetch("symbols").first["availability"] = [{"introduced" => {"minor" => 0, "major" => 14}, "domain" => "macOS"}]

    inventory = PublicAPIInventory.render([first])
    assert_equal PublicAPIInventory.render([second]), inventory
    assert_equal 1, inventory.lines.size
  end

  def test_signature_drift_fails_even_when_the_compiler_identifier_is_unchanged
    Tempfile.create("undokit-api-inventory-") do |baseline|
      baseline.write(DECLARATION)
      baseline.flush
      inventory = PublicAPIInventory.render([graph("func undo() -> HistorySubmissionResult")])

      _stdout, stderr = capture_io do
        failure = assert_raises(SystemExit) { PublicAPIInventory.check!(baseline.path, inventory) }
        refute failure.success?
      end
      assert_includes stderr, "-#{DECLARATION}"
      assert_includes stderr, "+HistorySession.undo()\tswift.method\tpublic\tfunc undo() -> HistorySubmissionResult\n"
    end
  end
end
