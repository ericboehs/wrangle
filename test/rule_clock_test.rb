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

  def test_no_limit_never_expires
    now = 0.0
    clock = RuleClock.new(nil, clock: -> { now })
    now = 1e6

    refute_predicate clock, :expired?
  end
end
