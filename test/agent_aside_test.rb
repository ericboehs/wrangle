# frozen_string_literal: true

require "test_helper"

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

  def test_uncertain_words_do_not_cancel_or_grant
    event("hold")
    event("remark", text: "purple rain")
    assert_match(/perhaps not to you/, @sent.fetch(0)[:message])
    assert_equal "find roses", @run.said
    refute File.exist?(File.join(@dir, "corrections"))
  end
end
