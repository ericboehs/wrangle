# frozen_string_literal: true

require "test_helper"
require "stringio"
require "timeout"

class AgentAsideTest < Minitest::Test
  def setup
    super
    @session = Wrangle::AgentSession.new(front: -> { %w[Leaf garden.leaf] })
    @run = Wrangle::AgentRun.new(said: "find roses", pins: [%w[Leaf garden.leaf]], asks: true)
    @session.instance_variable_set(:@run, @run)
    @session.instance_variable_set(:@request, { id: 7 })
    @dir = Dir.mktmpdir
    @session.instance_variable_set(:@dir, @dir)
    @sent = []
    sent = @sent
    @session.define_singleton_method(:raw_send) { |message| sent << message }
    @session.define_singleton_method(:to_pi) { |message| sent << message }
  end

  def teardown
    FileUtils.remove_entry(@dir)
    super
  end

  def event(type, **fields)
    capture_io { @session.send(:app_event, { type:, request: 7, **fields }.transform_keys(&:to_s)) }.first
  end

  def test_exclusive_grant_and_neutral_notice
    @run.approved = "old"
    @run.last_all = %w[Leaf garden.leaf]
    event("hold")
    assert_empty event("aside", id: 1, request: 6)
    assert_equal "ready", JSON.parse(event("aside", id: 1))["type"]
    assert_nil JSON.parse(@run.hand_over(held: true))["approved"]
    event("resume")
    assert File.exist?(File.join(@dir, "hold"))
    event("changed", id: 2, action: "open")
    assert_empty @sent
    event("changed", id: 1, action: "open", text: "open secret.example")
    assert_equal "find roses", @run.said
    assert_equal [%w[Leaf garden.leaf]], @run.pins
    assert_nil @run.last_all
    assert_equal @run.said.lines.size, @run.cleared
    assert_equal 1, @sent.size
    refute_match(/secret|corrects/, @sent.first[:message])
    assert_match(/look again/i, @sent.first[:message])
    event("resume")
    refute File.exist?(File.join(@dir, "hold"))
  end

  def test_waits_for_tool_exit_and_discards_late_permission
    reader, writer = IO.pipe
    @session.instance_variable_set(:@tell_tool, writer)
    event("hold")
    assert_empty event("aside", id: 4)
    assert_equal "hold\ncorrected\n", reader.read_nonblock(200)
    @run.approved = "late"
    out, = capture_io { @session.send(:tool_done, "old", @run, "", "", "", 0, writer) }
    assert_equal 4, JSON.parse(out)["id"]
    assert_nil JSON.parse(@run.hand_over(held: true))["approved"]
  ensure
    reader.close
    writer.close
  end

  def test_held_tool_and_stale_act_cannot_press
    event("hold")
    event("aside", id: 7)
    click = { "placeholder" => JSON.generate(["act", "click Flower"]), "id" => "click" }
    @session.send(:tool_request, click)
    assert @sent.pop[:cancelled]
    event("changed", id: 7, action: "wheel")
    event("resume")
    @session.send(:tool_request, click)
    assert_match(/Look again/, JSON.parse(@sent.pop[:value])["stdout"])
    assert_equal 1, @sent.size
  end

  def test_rules_hide_even_the_action_and_never_leak_the_app
    rules = [{ "apps" => ["Leaf"], "model" => "test/garden" }]
    @session.instance_variable_set(:@models, Wrangle::AgentModels.new("agent" => { "rules" => rules }))
    event("hold")
    event("aside", id: 7)
    event("changed", id: 7, action: "open", text: "open Leaf")
    refute_match(/open|Leaf/, @sent.fetch(0)[:message])
    event("aside", id: 8)
    event("changed", id: 8, action: "unverified-close")
    refute_match(/close/i, @sent.fetch(1)[:message])
    assert_match(/may or may not have run/, @sent.fetch(1)[:message])
    assert_equal "find roses", @run.said
    assert_equal [%w[Leaf garden.leaf]], @run.pins
  end

  def test_an_addition_reaches_the_agent_without_cancelling_its_tool
    event("hold")
    event("remark", text: "also include daisies", directed: true)
    assert_match(/also include daisies/, @sent.fetch(0)[:message])
    assert File.exist?(File.join(@dir, "hold"))
    refute File.exist?(File.join(@dir, "corrections"))
  end

  def test_only_a_directed_addition_pins_the_same_front_app
    @session.instance_variable_set(:@front, -> { %w[Ivy garden.ivy] })
    event("remark", text: "purple rain", directed: false, app: "garden.ivy")
    event("remark", text: "click Daisy", directed: true, fallback: true, app: "garden.ivy")
    event("remark", text: "write here", directed: true, app: "garden.rose")
    assert_equal [%w[Leaf garden.leaf]], @run.pins
    guard = Wrangle::AgentGuard.new(front: %w[Ivy garden.ivy], spoken: "", run: @run)
    assert_raises(Wrangle::AgentGuard::Refused) { guard.look }
    reply = event("remark", text: "write here", directed: true, app: "garden.ivy")
    assert_includes guard.look, "Ivy"
    assert_equal "received", JSON.parse(reply)["type"]
  end

  def test_look_during_aside_is_not_a_stop
    event("hold")
    event("aside", id: 1)
    @session.send(:tool_request, { "placeholder" => JSON.generate(["look"]), "id" => "look" })
    assert_equal "The user did something meanwhile. Look again.", JSON.parse(@sent.pop.fetch(:value))["stdout"]
  end

  def test_withdrawal_releases_a_pending_or_late_grant
    event("hold")
    event("aside", id: 1)
    event("withdraw", id: 1)
    event("resume")
    refute File.exist?(File.join(@dir, "hold"))
    assert_empty @sent
  end

  def test_withdrawal_before_ready_cannot_grant_after_tool_exit
    reader, writer = IO.pipe
    @session.instance_variable_set(:@tell_tool, writer)
    event("hold")
    assert_empty event("aside", id: 4)
    event("withdraw", id: 4)
    event("resume")
    out, = capture_io { @session.send(:tool_done, "old", @run, "", "", "", 0, writer) }
    assert_empty out
    refute File.exist?(File.join(@dir, "hold"))
  ensure
    reader.close
    writer.close
  end

  def test_unverified_close_warns_the_agent
    event("hold")
    event("aside", id: 1)
    event("changed", id: 1, action: "unverified-close")
    assert_includes @sent.fetch(0)[:message], "Couldn't check whether it closed"
    assert_match(/do not repeat/i, @sent.fetch(0)[:message])
  end

  def test_timeout_never_suggests_repeating_a_step
    event("hold")
    event("aside", id: 1)
    event("changed", id: 1, action: "unknown")
    assert_match(/may or may not have run/i, @sent.fetch(0)[:message])
    assert_match(/do not repeat/i, @sent.fetch(0)[:message])
  end

  def test_uncertain_words_do_not_cancel_or_grant
    event("hold")
    event("remark", text: "purple rain")
    assert_match(/perhaps not to you/, @sent.fetch(0)[:message])
    assert_equal "find roses", @run.said
    refute File.exist?(File.join(@dir, "corrections"))
  end

  def test_events_are_ignored_after_the_request_ended
    @session.instance_variable_set(:@request, nil)
    event("hold")
    refute File.exist?(File.join(@dir, "hold"))
    assert_empty @sent
  end

  def test_aside_needs_a_held_idle_request_with_an_integer_id
    event("aside", id: 1)
    assert_empty @sent
    event("hold")
    event("aside", id: "1")
    assert_empty @sent
    @session.instance_variable_set(:@asked, { id: 1 })
    event("aside", id: 2)
    assert_empty @sent
    @session.instance_variable_set(:@asked, nil)
    @session.instance_variable_set(:@replay, Object.new)
    event("aside", id: 3)
    assert_empty @sent
    @session.instance_variable_set(:@replay, nil)
    assert_equal "ready", JSON.parse(event("aside", id: 4))["type"]
  end

  def test_a_grant_is_sent_once_even_when_the_tool_ends_after_it
    event("hold")
    assert_equal "ready", JSON.parse(event("aside", id: 1))["type"]
    out, = capture_io { @session.send(:tool_done, "old", @run, "", "", "", 0) }
    refute_includes out, "\"ready\""
  end

  def test_withdrawal_for_another_request_is_ignored
    event("hold")
    event("aside", id: 1)
    event("withdraw", id: 2)
    event("withdraw")
    event("changed", id: 1, action: "click")
    assert_includes @sent.last[:message], "Observation only"
  end

  def test_settlement_waits_while_the_user_has_the_floor
    event("hold")
    event("aside", id: 1)
    out, = capture_io { @session.send(:settle, { "aborted" => false }) }
    assert_empty out
    out = event("withdraw", id: 1)
    assert_equal "done", JSON.parse(out)["type"]
  end

  def test_changed_after_settlement_finishes_without_steering
    event("hold")
    event("aside", id: 1)
    out, = capture_io { @session.send(:settle, { "aborted" => false }) }
    assert_empty out
    @sent.clear
    out = event("changed", id: 1, action: "open", text: "open secret")
    assert_equal "done", JSON.parse(out)["type"]
    assert_empty @sent
  end

  def test_changed_without_action_only_refreshes
    event("hold")
    event("aside", id: 1)
    assert_empty event("changed", id: 1)
    assert_empty @sent
    @session.send(:tool_request, { "placeholder" => JSON.generate(["act", "scroll down"]), "id" => "act" })
    assert_match(/Screen changed/, JSON.parse(@sent.pop.fetch(:value))["stdout"])
  end

  def fake_look_tool
    queue = Queue.new
    @session.instance_variable_set(:@queue, queue)
    status = Struct.new(:exitstatus).new(0)
    tool = Struct.new(:value, :pid).new(status, nil)
    @session.define_singleton_method(:start_tool) do |_args|
      @tool = tool
      [StringIO.new, StringIO.new, StringIO.new]
    end
    queue
  end

  def refresh_after_aside
    event("hold")
    event("aside", id: 1)
    event("changed", id: 1, action: "click")
    @sent.clear
  end

  def test_look_during_refresh_is_allowed_and_clears_it
    refresh_after_aside
    queue = fake_look_tool
    @session.send(:tool_request, { "placeholder" => JSON.generate(["look"]), "id" => "look" })
    kind, args = Timeout.timeout(2) { queue.pop }
    assert_equal :tool, kind
    capture_io { @session.send(:tool_done, args[0], args[1], args[2], args[3], args[4], 0, args[6]) }
    @sent.clear
    @session.send(:tool_request, { "placeholder" => JSON.generate(["act", "scroll down"]), "id" => "act" })
    kind, args = Timeout.timeout(2) { queue.pop }
    assert_equal :tool, kind
    assert(@sent.none? { _1[:value].to_s.include?("Screen changed") })
    capture_io { @session.send(:tool_done, args[0], args[1], args[2], args[3], args[4], 0, args[6]) }
  end

  def test_look_without_an_exit_status_leaves_the_refresh
    refresh_after_aside
    queue = fake_look_tool
    @session.send(:tool_request, { "placeholder" => JSON.generate(["look"]), "id" => "look" })
    kind, args = Timeout.timeout(2) { queue.pop }
    assert_equal :tool, kind
    capture_io { @session.send(:tool_done, args[0], args[1], args[2], args[3], args[4], nil, args[6]) }
    @sent.clear
    @session.send(:tool_request, { "placeholder" => JSON.generate(["act", "scroll down"]), "id" => "act" })
    assert_match(/Screen changed/, JSON.parse(@sent.pop.fetch(:value))["stdout"])
  end

  def test_a_late_result_for_another_run_is_cancelled_and_does_not_grant
    reader, writer = IO.pipe
    @session.instance_variable_set(:@tell_tool, writer)
    event("hold")
    assert_empty event("aside", id: 4)
    out, = capture_io do
      @session.send(:tool_done, "old", Wrangle::AgentRun.new, "", "", "", 0, writer)
    end
    assert_empty out
    assert @sent.last[:cancelled]
  ensure
    reader.close
    writer.close
  end

  def test_remark_is_ignored_while_a_question_or_replay_is_active
    @session.instance_variable_set(:@asked, { id: 1 })
    event("remark", text: "also include daisies", directed: true)
    assert_empty @sent
    assert_equal "find roses", @run.said
    refute File.exist?(File.join(@dir, "corrections"))
    @session.instance_variable_set(:@asked, nil)
    @session.instance_variable_set(:@replay, Object.new)
    event("remark", text: "also include daisies", directed: true)
    assert_empty @sent
  end

  def test_tool_requests_without_a_request_are_cancelled
    @session.instance_variable_set(:@request, nil)
    @session.send(:tool_request, { "placeholder" => JSON.generate(["look"]), "id" => "look" })
    assert @sent.pop[:cancelled]
  end

  def test_a_tool_request_with_bad_arguments_is_cancelled
    @session.send(:tool_request, { "placeholder" => "{", "id" => "bad" })
    assert @sent.pop[:cancelled]
  end
end
