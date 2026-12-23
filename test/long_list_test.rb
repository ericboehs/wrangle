# frozen_string_literal: true

require_relative "test_helper"
require "json"
require "open3"

# Mail's message list: a table of 300 rows and a column, 6 rows on screen, each row > cell > unknown > texts,
# with a settable selection and no press action. Rows scrolled away are built only when asked for, so
# reading them all ran out of time and the list was never offered.
class LongListTest < Minitest::Test
  HELPER = File.expand_path("../lib/wrangle/macos/helper.swift", __dir__)

  CASES = {
    "on screen, then the column" => ["total: 301, rows: 300, visible: [0, 1, 2, 3, 4, 5], closer: false",
                                     [0, 1, 2, 3, 4, 5, 300]],
    "scrolled to the middle" => ["total: 301, rows: 300, visible: [151, 150], closer: false", [150, 151, 300]],
    "an index that is not a child" => ["total: 301, rows: 300, visible: [-1, 7, 900], closer: false", [7, 300]],
    "looking closer fills up from the top" => ["total: 301, rows: 300, visible: [150], closer: true",
                                               [150, 300, *0..117]],
    "a short list is read whole" => ["total: 11, rows: 10, visible: [4, 5], closer: false", [*0..10]],
    "no word on what is visible" => ["total: 301, rows: 300, visible: nil, closer: false", [*0..119]]
  }.freeze

  def test_the_rows_on_screen_are_read_first
    needs_swift
    function = File.read(HELPER)[/^func childIndexes.*?^}\n(?=\/\/ end childIndexes)/m]
    refute_nil function, "childIndexes moved: update this test"
    calls = CASES.values.map { |arguments, _| "print(childIndexes(#{arguments}, limit: 120, unscrolled: 40))" }
    output, status = Dir.mktmpdir do |dir|
      File.write(File.join(dir, "main.swift"), [function, *calls].join("\n"))
      Open3.capture2e("/usr/bin/swift", File.join(dir, "main.swift"))
    end
    assert_predicate status, :success?, output
    CASES.zip(output.lines) { |(name, (_, wanted)), line| assert_equal wanted, JSON.parse(line), name }
  end

  def test_message_rows_can_be_told_apart_and_the_rest_looked_at_closer
    state = Wrangle::DesktopObservation.new(scope: scope, snapshot: snapshot, window: window).state
    table, *rows = state["candidates"]
    assert_equal [["DRILL"], 294], [table["operations"], table["children_count"]]
    assert_equal 6, rows.length
    assert_equal ["Sender 0 · 11/28/26 · Subject 0", ["PRESS"]], rows.first.values_at("label", "operations")
    assert state.dig("coverage", "truncated")
  end

  def test_a_row_that_names_a_consequence_still_asks
    policy = Wrangle::DesktopPolicy.new
    row = ->(label) { { "role" => "row", "label" => label } }
    refute policy.assess(scope:, candidate: row["Ann · 11/28/26 · Lunch"], operation: "PRESS").consequential
    assert policy.assess(scope:, candidate: row["Ann · 11/28/26 · Please confirm"], operation: "PRESS").consequential
  end

  private

  def scope
    Wrangle::MacOSDriver::Scope.new(id: "scope-1", root: "w-1", app: "Fixture", bundle_id: "com.example.fixture",
                                    pid: 42, process_instance: "proc-42", bounds: {}, display_id: "display-1",
                                    attached_at: "now")
  end

  def window = { "id" => "w-1", "process_instance" => "proc-42", "bounds" => {}, "visible" => true }

  def snapshot
    rows = Array.new(6) do |index|
      texts = ["Sender #{index}", "11/28/26", "Subject #{index}"]
      { "ref_id" => "@s:r#{index}", "role" => "row", "subrole" => "tablerow", "name" => texts.join(" · "),
        "operations" => ["PRESS"], "states" => [], "children" => [
          { "role" => "cell", "children" => [
            { "role" => "unknown", "children" => texts.map { |text| { "role" => "statictext", "name" => text } } }
          ] }
        ] }
    end
    { "snapshot_id" => "s", "complete" => false, "window" => { "id" => "w-1" },
      "tree" => { "role" => "window", "children" => [
        { "ref_id" => "@s:t", "role" => "table", "name" => "messages", "operations" => [], "children_count" => 294,
          "children" => rows + [{ "role" => "column", "name" => "" }] }
      ] } }
  end
end
