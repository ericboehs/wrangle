# frozen_string_literal: true

require "json"
require_relative "test_helper"
require_relative "../bench/run"

# The stepper-vnc runner: the page is opened under the game's session by the bench, pi gets only
# the vnc tool, and the results count vnc actions and ground calls.
class BenchVncTest < Minitest::Test
  include Bench

  def task
    { "id" => "password-game", "url" => "https://neal.fun/password-game/", "keep_open" => true,
      "goal" => "Play The Password Game.", "rule_limit" => 420 }
  end

  def test_prompt_says_the_page_is_open_and_only_vnc_is_available
    prompt = stepper_vnc_prompt(task, "http://127.0.0.1:8766")

    assert_match(/already open in Safari on the remote macOS screen/, prompt)
    assert_match(/Use only the vnc tool/, prompt)
    assert_match(/NEW Safari\s+window/, prompt)
    assert_match(/Never press cmd\+l, cmd\+w or cmd\+r while the game window is in front/, prompt)
    assert_match(/Task: Play The Password Game\./, prompt)
    assert_match(/ANSWER:/, prompt)
  end

  def test_vnc_env_points_at_the_guest_and_passes_grounder_and_detector_through
    define_singleton_method(:vm) { "wrangle-bench" }
    define_singleton_method(:sh) { |*_args, **_opts| ["192.168.64.62\n", 0] }
    old = ENV.to_h.slice("WRANGLE_VNC_GROUNDER", "WRANGLE_VNC_GROUNDER_ESCALATE", "WRANGLE_VNC_DETECTOR",
                         "WRANGLE_VNC_DETECTOR_WEIGHTS", "WRANGLE_VNC_CLIPBOARD_CMD")
    ENV["WRANGLE_VNC_GROUNDER"] = "http://127.0.0.1:8090/v1"
    ENV["WRANGLE_VNC_GROUNDER_ESCALATE"] = "http://127.0.0.1:8091/v1"
    ENV["WRANGLE_VNC_DETECTOR"] = "python detect.py"
    ENV["WRANGLE_VNC_DETECTOR_WEIGHTS"] = "/tmp/model.pt"
    env = vnc_env(task, false)

    assert_equal "192.168.64.62:5900", env["WRANGLE_VNC"]
    assert_equal "admin", env["WRANGLE_VNC_USERNAME"]
    assert_equal File.expand_path("~/.wrangle/vnc/tart-bench.pass"), env["WRANGLE_VNC_PASSWORD_FILE"]
    assert_equal "http://127.0.0.1:8090/v1", env["WRANGLE_VNC_GROUNDER"]
    assert_equal "python detect.py", env["WRANGLE_VNC_DETECTOR"]
    assert_equal "tart exec -i wrangle-bench env LANG=en_US.UTF-8 pbcopy", env["WRANGLE_VNC_CLIPBOARD_CMD"]
    refute env.key?("WRANGLE_BIN"), "the vnc tool runs on the host, not through vm-wrangle"
  ensure
    old.each_key { |key| ENV[key] = old[key] }
  end

  def test_pi_runs_under_fnox_only_when_the_provider_key_is_missing
    model = "baseten/deepseek-ai/DeepSeek-V4.1-Flash-1214-Fast"

    assert_equal %w[fnox exec -- pi], pi_command(model, env: {}, fnox: true)
    assert_equal %w[pi], pi_command(model, env: { "BASETEN_API_KEY" => "x" }, fnox: true)
    assert_equal %w[pi], pi_command(model, env: {}, fnox: false), "without fnox, pi runs as before"
    assert_equal %w[pi], pi_command("openai-codex/gpt-6", env: {}, fnox: true), "subscription logins need no key"
    assert_equal %w[fnox exec -- pi], pi_command("fireworks-nexus/accounts/x", env: {}, fnox: true)
  end

  def test_zoom_reset_sends_cmd_0_to_the_guest_over_vnc
    sent = []
    define_singleton_method(:sh) { |*args, **opts| sent << [args, opts[:env]] and ["", 0] }
    reset_vnc_zoom({ "WRANGLE_VNC" => "192.168.64.62:5900" })

    args, env = sent.first

    assert_equal %w[vnc key cmd+0], args.last(3)
    assert_equal "192.168.64.62:5900", env["WRANGLE_VNC"]
  end

  def test_run_stepper_vnc_counts_vnc_actions_and_ground_escalations
    events = [
      { "type" => "tool_execution_start", "args" => { "action" => "observe" } },
      { "type" => "tool_execution_start", "args" => { "action" => "ground", "description" => "the box" } },
      { "type" => "tool_execution_start", "args" => { "action" => "click", "ref" => 3 } },
      { "type" => "tool_execution_start", "args" => { "action" => "type", "text" => "abc" } },
      { "type" => "message_end",
        "message" => { "role" => "toolResult", "toolName" => "vnc",
                       "content" => [{ "type" => "text",
                                       "text" => "point 10,20  (model 1,2 of 1000; Holo4 escalated: no ref)" }] } },
      { "type" => "message_end",
        "message" => { "role" => "assistant",
                       "content" => [{ "type" => "text", "text" => "ANSWER: done" }] } }
    ]
    out = events.map { JSON.generate(_1) }.join("\n")
    define_singleton_method(:stepper_vnc_pi) { |*_args| [out, 0] }
    define_singleton_method(:save_transcript) { |*_args| nil }
    define_singleton_method(:wrangle) { |*_args, **_opts| ["", 0] }
    row = run_stepper_vnc(task, "http://127.0.0.1:8766", "baseten/model")

    assert_equal 4, row["tool_calls"]
    assert_equal({ "observe" => 1, "ground" => 1, "click" => 1, "type" => 1 }, row["vnc_actions"])
    assert_equal 1, row["ground_calls"]
    assert_equal 1, row["ground_escalations"]
    assert_equal "done", row["answer"]
  end
end
