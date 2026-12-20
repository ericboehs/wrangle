# frozen_string_literal: true

require "test_helper"

# Predicted steps come from one planner call; they name controls by role and label and text only by
# an index into the offered values, and a malformed prediction is dropped whole.
class PlannerStepsTest < Minitest::Test
  OBSERVATION = { "candidates" => [{ "role" => "image", "label" => "draft.txt",
                                     "operations" => %w[OPEN SELECT] }] }.freeze

  def planner(reply)
    transport = lambda do |_body|
      { "output" => [{ "content" => [{ "type" => "output_text", "text" => JSON.generate(reply) }] }] }
    end
    Wrangle::Planner.new(api_key: "test", transport:)
  end

  def step(leg, operation, role, label, text_index = nil)
    { "leg" => leg, "operation" => operation, "role" => role, "label" => label, "text_index" => text_index }
  end

  def test_valid_steps_come_back_normalized
    reply = { "legs" => %w[Select Rename],
              "steps" => [step(0, "SELECT", "Image", " draft.txt "),
                          step(1, "SET_TEXT", "textfield", "In-place editor", 0)] }
    planned = planner(reply).plan_steps(goal: "g", app: "Finder", observation: OBSERVATION,
                                        text_values: ["final.txt"])
    assert_equal %w[Select Rename], planned["legs"]
    expected = { "leg" => 0, "operation" => "SELECT", "role" => "image", "label" => "draft.txt", "text_index" => nil }
    assert_equal expected, planned["steps"].first
    assert_equal 0, planned["steps"].last["text_index"]
  end

  def test_text_without_an_offered_value_or_a_bad_leg_drops_the_prediction
    [[step(0, "SET_TEXT", "textfield", "Name", 3)], [step(4, "PRESS", "button", "OK")],
     [step(0, "SELECT", "image", " ")]].each do |steps|
      planned = planner({ "legs" => ["Do it"], "steps" => steps })
                .plan_steps(goal: "g", app: "Finder", observation: OBSERVATION, text_values: ["final.txt"])
      assert_empty planned["steps"]
    end
  end

  def test_one_based_legs_are_shifted
    reply = { "legs" => %w[Select Rename],
              "steps" => [step(1, "SELECT", "image", "draft.txt"), step(2, "KEY_RETURN", "list", "icon view")] }
    planned = planner(reply).plan_steps(goal: "g", app: "Finder", observation: OBSERVATION)
    assert_equal([0, 1], planned["steps"].map { _1["leg"] })
  end

  def test_effort_is_sent_and_validated
    sent = nil
    transport = lambda do |body|
      sent = body
      { "output" => [{ "content" => [{ "type" => "output_text", "text" => '{"legs":["a"],"steps":[]}' }] }] }
    end
    Wrangle::Planner.new(api_key: "k", effort: "low", transport:).plan_steps(goal: "g", app: "A",
                                                                             observation: OBSERVATION)
    assert_equal({ "effort" => "low" }, sent["reasoning"])
    assert_raises(Wrangle::ConfigurationError) do
      Wrangle::Planner.build("openai:gpt-6-luna:turbo", environment: { "OPENAI_API_KEY" => "k" })
    end
    assert_equal "gpt-6-luna",
                 Wrangle::Planner.build("openai:gpt-6-luna:low", environment: { "OPENAI_API_KEY" => "k" }).model
  end

  def test_fast_tier_is_sent
    sent = nil
    transport = lambda do |body|
      sent = body
      { "output" => [{ "content" => [{ "type" => "output_text", "text" => '{"legs":["a"],"steps":[]}' }] }] }
    end
    Wrangle::Planner.new(api_key: "k", tier: "fast", transport:).plan_steps(goal: "g", app: "A",
                                                                            observation: OBSERVATION)
    assert_equal "fast", sent["service_tier"]
    assert_raises(Wrangle::ConfigurationError) do
      Wrangle::Planner.build("openai:gpt-6.1-terra:low:turbo", environment: { "OPENAI_API_KEY" => "k" })
    end
  end
end
