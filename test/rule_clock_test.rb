# frozen_string_literal: true

require "test_helper"
require_relative "../bench/rule_clock"

# A staged benchmark task ends when one stage outlasts its limit; the stage is the highest
# "Rule N" in the agent's own tool results, and its clock restarts only when that number rises.
class RuleClockTest < Minitest::Test
  def event(role, content)
    JSON.generate({ "type" => "message_end", "message" => { "role" => role, "content" => content } })
  end

  def result(text) = event("toolResult", [{ "type" => "text", "text" => text }])

  def test_the_clock_restarts_only_when_a_new_rule_appears
    now = 0.0
    clock = RuleClock.new(300, clock: -> { now })

    clock.line(result("Rule 1 Your password must be at least 5 characters"))
    now = 200.0
    clock.line(result("Rule 2 must include a number. Rule 1 ..."))
    now = 450.0
    clock.line(result("Rule 1 again, and Rule 2"))
    clock.line(event("assistant", "Rule 9"))
    clock.line("not json")

    assert_equal 2, clock.rule
    assert_in_delta 250.0, clock.elapsed
    refute_predicate clock, :expired?
    now = 501.0

    assert_predicate clock, :expired?
  end

  # A lookup page about the game names rules the run has not reached: only the game's session counts.
  def test_only_the_game_session_moves_the_rule
    clock = RuleClock.new(300, clock: -> { 0.0 })
    lookup = { "role" => "toolResult", "toolName" => "safari", "details" => { "session" => "lookup" },
               "content" => [{ "type" => "text", "text" => "Rule 32 answers..." }] }
    notes = { "role" => "toolResult", "toolName" => "desktop", "details" => { "session" => "pi-desktop" },
              "content" => [{ "type" => "text", "text" => "R24 Rule 30" }] }
    game = { "role" => "toolResult", "toolName" => "safari", "details" => { "session" => "pi" },
             "content" => [{ "type" => "text", "text" => "Rule 21 not strong enough" }] }
    [lookup, notes, game].each { clock.line(JSON.generate({ "type" => "message_end", "message" => _1 })) }

    assert_equal 21, clock.rule
  end

  # The vnc tool's observe OCR text is the remote screen, so its "Rule N" lines move the clock too;
  # other tools (a lookup through desktop or safari) still do not.
  def test_vnc_results_move_the_rule_and_other_tools_do_not
    clock = RuleClock.new(300, clock: -> { 0.0 })
    vnc = { "role" => "toolResult", "toolName" => "vnc", "details" => { "action" => "observe" },
            "content" => [{ "type" => "text", "text" => "Rule 5 Your password must include a number" }] }
    other = { "role" => "toolResult", "toolName" => "desktop", "details" => { "session" => "pi-desktop" },
              "content" => [{ "type" => "text", "text" => "Rule 30" }] }
    [other, vnc].each { clock.line(JSON.generate({ "type" => "message_end", "message" => _1 })) }

    assert_equal 5, clock.rule
  end

  def test_no_limit_never_expires
    now = 0.0
    clock = RuleClock.new(nil, clock: -> { now })
    now = 1e6

    refute_predicate clock, :expired?
  end
end
