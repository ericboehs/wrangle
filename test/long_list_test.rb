# frozen_string_literal: true

require_relative "test_helper"
require "fileutils"
require "json"
require "open3"

# Mail's message list: a table of 300 rows and a column, 6 rows on screen, each row > cell > unknown > texts,
# with a settable selection and no press action. Rows scrolled away are built only when asked for, so
# reading them all ran out of time and the list was never offered.
class LongListTest < Minitest::Test
  HELPER = File.expand_path("../lib/wrangle/macos/helper.swift", __dir__)

  # Swift expression => what it gives.
  CASES = {
    "on screen, then the column" =>
      ["childIndexes(total: 301, visible: [0, 1, 2, 3, 4, 5], others: [300], closer: false, limit: 120)",
       [0, 1, 2, 3, 4, 5, 300]],
    "scrolled to the middle" =>
      ["childIndexes(total: 301, visible: [151, 150], others: [300], closer: false, limit: 120)", [150, 151, 300]],
    "an index that is not a child" =>
      ["childIndexes(total: 301, visible: [-1, 7, 900], others: [300], closer: false, limit: 120)", [7, 300]],
    "looking closer fills up from the top" =>
      ["childIndexes(total: 301, visible: [150], others: [300], closer: true, limit: 120)", [150, 300, *0..117]],
    "no word on what is visible" =>
      ["childIndexes(total: 301, visible: nil, others: [], closer: false, limit: 120)", [*0..119]],
    "rows left out are off screen" =>
      ["rowsOffScreen(total: 301, listed: [4, 5, 300], visible: [4, 5], others: [300])", 298],
    "a visible row left out is a gap" =>
      ["rowsOffScreen(total: 301, listed: [4, 300], visible: [4, 5], others: [300])", 298],
    "nothing known is off screen" => ["rowsOffScreen(total: 301, listed: [0], visible: nil, others: [])", 0],
    "answers that settle a read" =>
      ["[0, -25212, -25205].map { settles($0, structure: true, again: false) }", [true] * 3],
    "a timeout, a dead element or no such call do not" =>
      ["[-25204, -25202, -25208].map { settles($0, structure: false, again: true) }", [false] * 3],
    "a plain failure settles only a repeated detail" =>
      ["[settles(-25200, structure: false, again: true), settles(-25200, structure: false, again: false), " \
       "settles(-25200, structure: true, again: true)]", [true, false, false]],
    "the listed row" => [%{#{refusal = "rowRefusal(expected: \"a\", now: \"a\", total: 9, totalNow: 9, text: \"x\", " \
                                       "neighbours: [\"y\"])"} == nil}, true],
    "another row" => ["#{refusal.sub('now: "a"', 'now: "b"')} != nil", true],
    "a row never seen" => ["#{refusal.sub('now: "a"', "now: nil")} != nil", true],
    "a longer list" => ["#{refusal.sub("totalNow: 9", "totalNow: 10")} != nil", true],
    "a list that does not answer" => ["#{refusal.sub("totalNow: 9", "totalNow: nil")} != nil", true],
    "a row without text" => ["#{refusal.sub('text: "x"', 'text: ""')} != nil", true],
    "a twin next to it" => ["#{refusal.sub('["y"]', '["y", "x"]')} != nil", true],
    "a neighbour that cannot be read" => ["#{refusal.sub('["y"]', "[nil]")} != nil", true],
    "a neighbour that says nothing" => ["#{refusal.sub('["y"]', '[""]')} != nil", true],
    "a table with rows" => [%{isRowList(role: "table", hasRows: true, shown: [])}, true],
    "Finder's icons" => [%{isRowList(role: "list", hasRows: false, shown: ["group", "image"])}, true],
    "a group of buttons" => [%{isRowList(role: "group", hasRows: false, shown: ["button"])}, false],
    "a group that says it has rows" => [%{isRowList(role: "group", hasRows: true, shown: ["row"])}, false],
    "a list of buttons" => [%{isRowList(role: "list", hasRows: false, shown: ["row", "button"])}, false]
  }.freeze

  def test_which_rows_are_read_and_which_may_be_acted_on
    needs_swift
    functions = File.read(HELPER)[%r{^// pure:.*?(?=^// end pure)}m]
    refute_nil functions, "the pure functions moved: update this test"
    calls = CASES.values.map { |expression, _| "print(#{expression})" }
    output, status = Dir.mktmpdir do |dir|
      File.write(File.join(dir, "main.swift"), [functions, *calls].join("\n"))
      Open3.capture2e("/usr/bin/swift", File.join(dir, "main.swift"))
    end
    assert_predicate status, :success?, output
    CASES.zip(output.lines) { |(name, (_, wanted)), line| assert_equal wanted, JSON.parse(line), name }
  end

  # The helper's own code over made-up accessibility answers: every AX call it makes is replaced, so
  # nothing on this Mac is read. Each check prints its name and whether it holds.
  def test_the_helper_over_made_up_elements
    needs_swift
    helper, tail = File.read(HELPER).split("// `helper --serve` stays running", 2)
    refute_nil tail, "the end of the helper moved: update this test"
    output, status = Dir.mktmpdir do |dir|
      File.write(File.join(dir, "main.swift"), helper + File.read("#{__dir__}/fixtures/long_list_checks.swift"))
      FileUtils.cp("#{__dir__}/fixtures/made_up_ax.swift", dir)
      built = Open3.capture2e("/usr/bin/xcrun", "swiftc", "-suppress-warnings", "-o", File.join(dir, "checks"),
                              File.join(dir, "main.swift"), File.join(dir, "made_up_ax.swift"))
      built.last.success? ? Open3.capture2e(File.join(dir, "checks")) : built
    end
    assert_predicate status, :success?, output
    assert_equal 22, output.lines.length, output
    assert_empty(output.lines.reject { |line| line.start_with?("ok ") })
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
