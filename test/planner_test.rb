# frozen_string_literal: true

require "test_helper"
require "wrangle/planner"

# The planner is the smart half of the hybrid loop, and its answers are untrusted like any model's:
# a rescue may only name a candidate and operation that were offered, and text only from the
# values the caller offered.
class PlannerTest < Minitest::Test
  OBSERVATION = { "candidates" => [
    { "role" => "row", "label" => "Wi-Fi", "operations" => ["PRESS"] },
    { "role" => "textfield", "label" => "Search", "operations" => %w[SET_TEXT CLEAR] }
  ] }.freeze

  def planner(reply)
    transport = lambda do |body|
      @sent = body
      { "output" => [{ "content" => [{ "type" => "output_text", "text" => JSON.generate(reply) }] }] }
    end
    Wrangle::Planner.new(api_key: "test", transport:)
  end

  def rescue_with(reply, text_values: [])
    planner(reply).rescue(goal: "g", leg: "l", observation: OBSERVATION, history: [], reason: "low_confidence",
                          text_values:)
  end

  def act(number, operation, text_index = nil)
    { "action" => "act", "number" => number, "operation" => operation, "text_index" => text_index, "legs" => nil }
  end

  def test_plan_returns_legs_and_sends_numbered_controls
    legs = planner({ "legs" => ["Open Wi-Fi", " "] }).plan(goal: "g", app: "Settings", observation: OBSERVATION)
    assert_equal ["Open Wi-Fi"], legs
    sent = JSON.parse(@sent["input"][0]["content"][0]["text"])
    assert_equal([1, 2], sent["controls"].map { _1["number"] })
    assert_equal "json_schema", @sent.dig("text", "format", "type")
  end

  def test_a_plan_with_no_legs_is_an_error
    assert_raises(Wrangle::ProviderError) { planner({ "legs" => [] }).plan(goal: "g", app: "a", observation: OBSERVATION) }
  end

  def test_rescue_acts_on_an_offered_candidate
    assert_equal({ "action" => "act", "number" => 1, "operation" => "PRESS", "text" => nil },
                 rescue_with(act(1, "PRESS")))
  end

  def test_rescue_refuses_a_candidate_that_was_not_offered
    assert_raises(Wrangle::ProviderError) { rescue_with(act(9, "PRESS")) }
  end

  def test_rescue_refuses_an_operation_the_candidate_does_not_offer
    assert_raises(Wrangle::ProviderError) { rescue_with(act(1, "SET_TEXT", 0), text_values: ["x"]) }
  end

  def test_rescue_types_only_offered_text
    assert_equal "Lisbon", rescue_with(act(2, "SET_TEXT", 0), text_values: ["Lisbon"])["text"]
    assert_raises(Wrangle::ProviderError) { rescue_with(act(2, "SET_TEXT", nil), text_values: ["Lisbon"]) }
  end

  def test_rescue_can_replan_finish_or_hand_off
    replanned = rescue_with({ "action" => "replan", "number" => nil, "operation" => nil, "text_index" => nil,
                              "legs" => ["Open Displays"] })
    assert_equal({ "action" => "replan", "legs" => ["Open Displays"] }, replanned)
    assert_equal "handoff", rescue_with({ "action" => "handoff", "number" => nil, "operation" => nil,
                                          "text_index" => nil, "legs" => nil })["action"]
  end

  def test_build_needs_a_known_provider_and_a_key
    assert_nil Wrangle::Planner.build(nil)
    assert_raises(Wrangle::ConfigurationError) { Wrangle::Planner.build("acme", environment: {}) }
    assert_raises(Wrangle::ConfigurationError) { Wrangle::Planner.build("openai", environment: {}) }
    assert_equal "gpt-6-luna",
                 Wrangle::Planner.build("openai:gpt-6-luna", environment: { "OPENAI_API_KEY" => "k" }).model
  end
end
