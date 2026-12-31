# frozen_string_literal: true

require "test_helper"

class AgentFinishTest < Minitest::Test
  def finish(text, observed: 2, refused: false)
    session = Wrangle::AgentSession.new
    session.instance_variable_set(:@acts, 1)
    session.instance_variable_set(:@corrections, 0)
    run = Wrangle::AgentRun.new(said: text)
    run.no! if refused
    %w[Blue Red].each { run.record_ran("step" => { "action" => "click", "says" => _1 }) }
    run.learn("{\"observed_step\":true}\n" * observed)
    session.send(:final_steps, run)
  end

  def test_proof_for_every_step_across_acts
    session = Wrangle::AgentSession.new
    session.instance_variable_set(:@acts, 2)
    session.instance_variable_set(:@corrections, 0)
    run = Wrangle::AgentRun.new(said: "Please open Sample Writer and then click Blue")
    run.record_ran("step" => { "action" => "open", "app" => "Sample Writer" })
    run.record_ran("step" => { "action" => "click", "says" => "Blue" })
    run.learn("{\"observed_step\":true}\n" * 2)
    assert_equal "Opened Sample Writer, then clicked “Blue”.", session.send(:final_steps, run)
    session.instance_variable_set(:@corrections, 1)
    assert_nil session.send(:final_steps, run)
  end

  def test_only_exact_targets_and_literal_typing
    session = Wrangle::AgentSession.new
    prove = ->(words, step) { session.send(:describe_step, words, step.transform_keys(&:to_s)) }
    assert_equal "typed the text", prove.call("Type hello world", action: "type", text: "hello world")
    assert_nil prove.call("Write a letter", action: "type", text: "hello world")
    assert_nil prove.call("Type red", action: "type", text: "blue")
    assert_equal "playback is paused", prove.call("pause", action: "pause")
    assert_nil prove.call("play", action: "pause")
    assert_equal "the address is in the browser", prove.call("Open https://example.com/x", action: "open", url: "https://example.com/x")
    assert_nil prove.call("Open https://example.com/x", action: "open", url: "https://example.com/y")
    assert_nil prove.call("scroll up", action: "wheel", to: "down")
    assert_nil prove.call("click Red", action: "click", says: "Red", number: 2)
  end

  def test_scroll_in_an_app_needs_both_proofs_and_the_right_app
    session = Wrangle::AgentSession.new
    session.instance_variable_set(:@corrections, 0)
    run = Wrangle::AgentRun.new(said: "Scroll down in Reader")
    run.record_ran("step" => { "action" => "open", "app" => "Reader" })
    run.record_ran("step" => { "action" => "wheel", "to" => "down" }, "app" => "Reader")
    run.learn("{\"observed_step\":true}\n")
    assert_nil session.send(:final_steps, run)
    run.learn("{\"observed_step\":true}\n")
    assert_equal "Opened Reader, then scrolled down.", session.send(:final_steps, run)
    run.ran.last["app"] = "Other"
    assert_nil session.send(:final_steps, run)
  end

  def test_only_complete_observed_orders
    order = "Click Blue then click Red"
    assert_equal "Clicked “Blue”, then clicked “Red”.", finish(order)
    assert_equal "Clicked “blue”, then clicked “red”.", finish("Could you tap blue and hit red")
    assert_nil finish(order, observed: 1)
    assert_nil finish(order, refused: true)
    assert_nil finish("#{order} and tell me what changed")
    assert_nil finish("#{order} then click Green")
    assert_nil finish("#{order}?")
  end

  def prove(said, steps)
    session = Wrangle::AgentSession.new
    session.instance_variable_set(:@corrections, 0)
    run = Wrangle::AgentRun.new(said:)
    steps.each { run.record_ran(_1) }
    run.learn("{\"observed_step\":true}\n" * steps.size)
    session.send(:final_steps, run)
  end

  def test_scroll_in_an_app_needs_the_opened_app_recorded
    steps = [{ "step" => { "action" => "open" } },
             { "step" => { "action" => "wheel", "to" => "down" }, "app" => "Reader" }]
    assert_nil prove("Scroll down in Reader", steps)
  end

  def test_two_playback_steps_are_not_summarized
    steps = [{ "step" => { "action" => "play", "app" => "Reader" }, "app" => "Reader" },
             { "step" => { "action" => "pause", "app" => "Reader" }, "app" => "Reader" }]
    assert_nil prove("play Reader then pause Reader", steps)
  end

  def test_unknown_action_is_not_summarized
    assert_nil prove("Hide Reader", [{ "step" => { "action" => "hide" }, "app" => "Reader" }])
  end

  def test_scroll_words_that_are_not_a_plain_direction_are_not_summarized
    step = { "action" => "wheel", "to" => "down" }
    assert_nil prove("Scroll down a little", [{ "step" => step, "app" => "Reader" }])
  end

  def test_open_wording_that_is_not_an_open_command_is_not_summarized
    step = { "action" => "open", "app" => "Reader" }
    assert_nil prove("Visit Reader", [{ "step" => step, "app" => "Reader" }])
  end
end
