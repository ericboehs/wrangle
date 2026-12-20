# frozen_string_literal: true

require "uri"

# Assisted runs (`--assisted`, implied by `--learn`): after five failed tries or three minutes on one
# rule, the agent may look that rule up, this game included. Fair-play runs never may. Either way
# the result says which rules were looked up, from the agent's own calls and from its declaration,
# so an assisted score is never mistaken for a fair-play one.
module Bench
  ASSIST_PROMPT = <<~TEXT
    Assisted run: if one rule is still unsolved after five tries or three minutes on it, you may look that
    rule up online, this game included (its rules, answers or walkthroughs), for that rule only; this
    overrides the rule against looking up the game. Name every rule you looked up this way in your final
    reply as "ASSISTED: rule N".
  TEXT

  # A lookup about the game itself: a search or page naming the Password Game or neal.fun's copy of it.
  GAME_LOOKUP = /password[\s+_-]*game|neal\.fun|nealfun/i

  module_function

  # The rules the agent looked the game up for: each game lookup counts against the highest rule the
  # page had shown when it was made, plus any rule it declared.
  def assisted_rules(events, final)
    rule = 0
    looked = []
    events.each do |event|
      next unless event["type"] == "message_end"

      message = event["message"] || {}
      Array(message["content"]).each do |part|
        if message["role"] == "assistant" && part["type"] == "toolCall"
          looked << rule if game_lookup?(part["arguments"] || {})
        elsif message["role"] != "assistant"
          rule = [rule, part["text"].to_s.scan(/\bRule (\d+)\b/).flatten.map(&:to_i).max.to_i].max
        end
      end
    end
    declared = final.to_s.scan(/ASSISTED:\s*rules?\s*((?:\d+|,|\s|and)+)/i).flatten.join(" ").scan(/\d+/).map(&:to_i)
    (looked + declared).reject(&:zero?).uniq.sort
  end

  def game_lookup?(args)
    return false unless %w[open search].include?(args["action"])

    target = [args["url"], args["query"]].compact.map do |value|
      URI.decode_www_form_component(value.to_s)
    rescue StandardError
      value.to_s
    end
    target.any? { _1.match?(GAME_LOOKUP) && !_1.include?("neal.fun/password-game") }
  end
end
