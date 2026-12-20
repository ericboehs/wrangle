# frozen_string_literal: true

require "test_helper"
require "json"
require_relative "../bench/assist"

# Assisted runs may look a stuck rule up, the game included; the result names those rules so an
# assisted score is never read as a fair-play one.
class BenchAssistTest < Minitest::Test
  def result(text)
    { "type" => "message_end",
      "message" => { "role" => "toolResult", "content" => [{ "type" => "text", "text" => text }] } }
  end

  def call(args)
    { "type" => "message_end",
      "message" => { "role" => "assistant",
                     "content" => [{ "type" => "toolCall", "name" => "safari", "arguments" => args }] } }
  end

  def test_game_lookups_count_against_the_rule_on_screen
    events = [
      result("Rule 20 ... Rule 21 Your password is not strong enough"),
      call({ "action" => "open", "url" => "https://www.google.com/search?q=wordle+answer" }),
      call({ "action" => "open", "url" => "https://www.google.com/search?q=password%20game%20rule%2021" }),
      call({ "action" => "open", "url" => "https://neal.fun/password-game/" })
    ]

    assert_equal [21], Bench.assisted_rules(events, "ANSWER: done")
  end

  def test_declared_rules_are_counted_and_general_searches_are_not
    events = [result("Rule 14"),
              call({ "action" => "open", "url" => "https://www.google.com/search?q=strong+password+meter" })]

    assert_empty Bench.assisted_rules(events, "ANSWER: done")
    assert_equal [21, 23], Bench.assisted_rules(events, "ASSISTED: rule 21 and 23\nANSWER: done")
  end

  def test_the_prompt_overrides_the_fair_play_lookup_rule_only_for_stuck_rules
    assert_match(/five tries or three minutes/, Bench::ASSIST_PROMPT)
    assert_match(/ASSISTED: rule N/, Bench::ASSIST_PROMPT)
  end
end
