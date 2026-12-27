# frozen_string_literal: true

require "test_helper"

class AgentGuardReplayTest < Minitest::Test
  URL = "https://github.com/settings/billing"

  def guard(run: nil, front: %w[Safari com.apple.Safari], spoken: "", asks: true)
    Wrangle::AgentGuard.new(front:, spoken:, run:, asks:, browser: -> { %w[Safari com.apple.Safari] })
  end

  def open_step(url) = { "action" => "open", "url" => url }

  def test_checked_steps_checks_raw_steps_without_parsing
    step = { "action" => "click", "says" => "Send", "wait" => 0.2 }
    checked = guard.checked_steps([step]).first
    assert_equal step, checked.step
    assert_equal ["the label may send, delete or buy"], checked.asks
    assert_equal "Safari", checked.app
    assert_raises(Wrangle::AgentGuard::Refused) do
      guard(front: %w[Notes com.apple.Notes]).checked_steps([{ "action" => "click", "says" => "Save" },
                                                             { "action" => "hide", "app" => "Notes" }])
    end
  end

  def test_granted_exact_address_does_not_ask_but_query_or_a_changed_character_does
    run = Wrangle::AgentRun.new(granted: [URL], pins: [%w[Safari com.apple.Safari]])
    assert_empty guard(run:).checked_steps([open_step(URL)]).first.asks
    assert_match(/did not name github.com/, guard(run:).checked_steps([open_step("#{URL}x")]).first.asks.join)
    assert_match(/\?/, guard(run:).checked_steps([open_step("#{URL}?q=1")]).first.asks.join)
    assert_match(/did not name/, guard(run:).checked_steps([open_step("https://gitlab.com/settings/billing")]).first.asks.join)
    run.take_over
    assert_match(/did not name/, guard(run:).checked_steps([open_step(URL)]).first.asks.join)
  end

  def test_said_is_public_and_replay_clicks_may_take_the_said_way
    g = guard(spoken: "click save")
    assert g.said?("Save")
    refute g.said?("Delete")
    click = Wrangle::AgentGuard::Checked.new(step: { "action" => "click", "says" => "Save", "wait" => 0.2 },
                                             asks: [], app: "Notes", bundle: "", selected: false)
    refute guard(run: Wrangle::AgentRun.new, spoken: "go to billing").said_click?(click)
    assert guard(run: Wrangle::AgentRun.new(replay: true), spoken: "go to billing").said_click?(click)
  end
end
