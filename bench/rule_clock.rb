# frozen_string_literal: true

require "json"

# How long a staged task has sat on its current stage. The Password Game shows each rule as
# "Rule N" once every earlier one is met, so the highest N in the agent's own tool results is the
# rule it is working on; a task with `rule_limit` (seconds) ends when one rule outlasts it, and is
# scored where it stopped. Reads pi's JSON event stream; never touches the page.
class RuleClock
  attr_reader :rule, :limit

  def initialize(limit, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
    @limit = limit
    @clock = clock
    @rule = 0
    @since = clock.call
  end

  # The highest "Rule N" in one tool result, counted only when the result came from the game's own
  # session: a lookup page about the game names rules the run has not reached. The vnc tool has no
  # wrangle session of its own: everything it reads is the remote screen, where the game is open.
  def self.rule_in(message, game: "pi")
    return 0 if message.nil? || message["role"] == "assistant"

    details = message["details"].is_a?(Hash) ? message["details"] : {}
    tool = message["toolName"]
    return 0 if tool && !%w[safari vnc].include?(tool)
    return 0 if details["session"] && details["session"] != game

    content = message["content"]
    text = content.is_a?(Array) ? content.filter_map { _1["text"] }.join(" ") : content.to_s
    text.scan(/\bRule (\d+)\b/).flatten.map(&:to_i).max.to_i
  end

  # One line of pi's --mode json output.
  def line(text)
    event = JSON.parse(text)
    return unless event["type"] == "message_end"

    reached = RuleClock.rule_in(event["message"])
    return unless reached > @rule

    @rule = reached
    @since = @clock.call
  rescue JSON::ParserError
    nil
  end

  def elapsed = @clock.call - @since

  def expired? = !@limit.nil? && elapsed > @limit
end
