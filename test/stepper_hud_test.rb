# frozen_string_literal: true

require "test_helper"
require_relative "../bench/stepper_hud"

# The recorded-run panel names the tools the agent has, and counts lookups the way each runner
# makes them. The test HUD records its lines instead of writing them into a guest.
class StepperHudTest < Minitest::Test
  class RecordingHud < StepperHud
    attr_reader :sent

    private

    def send_hud(text)
      (@sent ||= []) << text
    end
  end

  def hud(**)
    RecordingHud.new(machine: "vm", task: "The Password Game", model: "baseten/deepseek-ai/m", **)
  end

  def call(tool, args)
    JSON.generate({ "type" => "message_end",
                    "message" => { "role" => "assistant",
                                   "content" => [{ "type" => "toolCall", "name" => tool, "arguments" => args }] } })
  end

  def test_the_default_agent_is_the_safari_stepper
    panel = hud
    panel.finish("done")

    assert_includes panel.sent.last, "agent\tpi · safari + desktop + youtube tools"
  end

  def test_a_vnc_run_names_the_vnc_tool
    panel = hud(agent: "pi · vnc tool")
    panel.finish("done")

    assert_includes panel.sent.last, "agent\tpi · vnc tool"
    refute_includes panel.sent.last, "youtube"
  end

  def test_lookups_count_safari_lookup_sessions_and_new_vnc_windows
    panel = hud(agent: "pi · vnc tool")
    panel.line(call("safari", { "action" => "open", "session" => "lookup" }))
    panel.line(call("vnc", { "action" => "key", "key" => "cmd+n" }))
    panel.line(call("vnc", { "action" => "key", "key" => "cmd+a" }))
    panel.line(call("vnc", { "action" => "screenshot" }))
    panel.finish("done")

    assert_includes panel.sent.last, "calls\t4 · 1 shots · 2 lookups"
  end
end
