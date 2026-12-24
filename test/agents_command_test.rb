# frozen_string_literal: true

require "test_helper"

class AgentsCommandTest < Minitest::Test
  # A stand-in for the relay: records every call and answers from a script.
  class FakeLink
    attr_reader :asked, :listed, :addressed
    attr_accessor :available, :reply, :sessions_error

    def initialize(sessions)
      @sessions = sessions
      @available = true
      @asked = []
      @listed = 0
      @reply = "Fine."
    end

    def available? = @available

    def sessions
      @listed += 1
      raise Wrangle::AgentLink::Unavailable, sessions_error if sessions_error

      @sessions
    end

    def ask(pid, words, seconds:, name: nil, session_id: nil)
      @asked << [pid, words, seconds]
      @addressed = [name, session_id]
      reply.respond_to?(:call) ? reply.call : reply
    end
  end

  SESSIONS = [{ "name" => "Botsun Builder", "pid" => 11, "status" => "idle" },
              { "name" => "Wrangler", "pid" => 22, "status" => "tool:bash" }].freeze

  def setup
    super
    @link = FakeLink.new(SESSIONS)
    @out = StringIO.new
    @err = StringIO.new
    @command = Wrangle::AgentsCommand.new(link: @link, out: @out, err: @err)
  end

  def run_json(*argv)
    status = @command.run(argv)
    [status, JSON.parse(@out.string.lines.last)]
  end

  def test_parse_lists_only_when_it_might_name_an_agent_and_never_sends
    assert_equal({ "kind" => "none" }, @command.interpret("next tab"))
    assert_equal 0, @link.listed
    status, plan = run_json("parse", "ask Builder what broke the build")
    assert_equal 0, status
    assert_equal({ "kind" => "ask", "pid" => 11, "name" => "Botsun Builder", "words" => "what broke the build",
                   "names" => ["Botsun Builder", "Wrangler"] }, plan)
    assert_empty @link.asked
    assert_equal "none", @command.interpret("ask the weather for tomorrow")["kind"]
  end

  def test_status_requests_for_a_live_session_plan_an_ask_and_others_do_not
    plan = @command.interpret("what's Wrangler doing?")
    assert_equal({ "kind" => "ask", "pid" => 22, "name" => "Wrangler", "words" => "What's your status?",
                   "names" => ["Botsun Builder", "Wrangler"] }, plan)
    assert_equal "ask", @command.interpret("hey, check on Builder")["kind"]
    assert_equal "none", @command.interpret("what's the status of my build")["kind"]
    assert_equal "none", @command.interpret("open Botsun Builder")["kind"]
    assert_empty @link.asked
  end

  def test_words_for_a_missing_agent_never_fall_through_to_wrangle_do
    plan = @command.interpret("ask agent Zebra what broke the build")
    assert_equal "say", plan["kind"]
    plan = @command.interpret("ask Wrnglrr what broke the build")
    assert_equal ["say", "No agent named Wrnglrr", "Nothing was sent."], plan.values_at("kind", "heading", "text")
    @link.sessions_error = "relay died"
    plan = @command.interpret("ask Builder what broke")
    assert_equal ["say", "No agent named Builder"], plan.values_at("kind", "heading")
    assert_match(/relay died/, plan["text"])
    assert_equal "none", @command.interpret("tell me a joke")["kind"]
    assert_empty @link.asked
  end

  def test_other_names_pass_through_when_no_session_is_close
    ["ask Google how tall is Everest", "ask Claude what's on my screen", "ask Siri what time it is",
     "Tell Mom I'll be late", "ask Zebra what broke the build"].each do |text|
      assert_equal "none", @command.interpret(text)["kind"], text
    end
    plan = @command.interpret("tell my agents to stop")
    assert_equal ["say", "Ask one agent at a time"], plan.values_at("kind", "heading")
    assert_empty @link.asked
  end

  def test_ask_addresses_by_session_id_and_checks_the_name
    @link.instance_variable_set(:@sessions, [{ "name" => "Wrangler", "pid" => 22, "status" => "idle",
                                               "sessionId" => "abc-123" }])
    run_json("ask", "--json", "--pid", "22", "--name", "Wrangler", "--", "hi")
    assert_equal %w[Wrangler abc-123], @link.addressed
  end

  def test_listing_needs_no_tap
    plan = @command.interpret("ask my agents who is busy")
    assert_equal({ "kind" => "list", "heading" => "2 agents", "text" => "Botsun Builder — idle\nWrangler — busy (bash)",
                   "names" => ["Botsun Builder", "Wrangler"] }, plan)
    assert_equal 0, @command.run(%w[list])
    assert_equal "Botsun Builder — idle\nWrangler — busy (bash)\n", @out.string
  end

  def test_unclear_names_and_missing_relay_are_said
    @link.instance_variable_set(:@sessions, SESSIONS + [{ "name" => "Builder Bot", "pid" => 33, "status" => "idle" }])
    plan = @command.interpret("ask Builder hi")
    assert_equal "say", plan["kind"]
    assert_equal "“Builder” could be one of these", plan["heading"]
    @link.available = false
    plan = @command.interpret("which agents are running")
    assert_equal ["say", "Agents are not set up"], plan.values_at("kind", "heading")
    assert_match(/pi-agent-link-relay on PATH\) or set WRANGLE_AGENT_LINK/, plan["text"])
    assert_equal({ "kind" => "none" }, @command.interpret("ask Builder hi"))
    @link.available = true
    @link.sessions_error = "boom"
    assert_equal "say", @command.interpret("list my agents")["kind"]
    assert_equal "No agent named Builder", @command.interpret("ask Builder hi")["heading"]
  end

  def test_ask_sends_to_that_pid_only_while_it_still_has_that_name
    @link.reply = "Fixed it.\u202E Second sentence. Third one."
    status, answer = run_json("ask", "--json", "--pid", "22", "--name", "Wrangler", "--", "run the tests")
    assert_equal 0, status
    assert_equal [[22, "run the tests", 120]], @link.asked
    assert_equal({ "kind" => "reply", "heading" => "Wrangler says", "cut" => false,
                   "text" => "Fixed it. Second sentence. Third one.",
                   "speak" => "Fixed it. Second sentence." }, answer)
    status, answer = run_json("ask", "--json", "--pid", "11", "--name", "Wrangler", "--", "hi")
    assert_equal [1, "error", "Wrangler is not running"], [status, answer["kind"], answer["heading"]]
    assert_equal 1, @link.asked.length
  end

  def test_long_answers_are_cut_and_timeouts_said
    @link.reply = Array.new(30) { |i| "Line #{i}." }.join("\n")
    _, answer = run_json("ask", "--json", "--pid", "22", "--name", "Wrangler", "--timeout", "30", "hi")
    assert answer["cut"]
    assert_equal 13, answer["text"].lines.length
    assert_match(/… \(cut; the whole answer is in Wrangler\)\z/, answer["text"])
    assert_equal "Line 0. Line 1.", answer["speak"]
    assert_equal 30, @link.asked.last.last

    @link.reply = nil
    status, answer = run_json("ask", "--json", "--pid", "22", "--name", "Wrangler", "hi")
    assert_equal [1, "timeout", "No answer from Wrangler"], [status, answer["kind"], answer["heading"]]

    @link.reply = -> { raise Wrangle::AgentLink::Unavailable, "relay died" }
    _, answer = run_json("ask", "--json", "--pid", "22", "--name", "Wrangler", "hi")
    assert_equal({ "kind" => "error", "heading" => "Could not ask Wrangler", "text" => "relay died" }, answer)
  end

  def test_usage
    assert_equal 2, @command.run(%w[ask --pid 22 hi])
    assert_equal 2, @command.run(%w[ask --pid 22 --name Wrangler])
    assert_equal 2, @command.run(%w[bogus])
    assert_equal 2, @command.run([])
    assert_equal 0, @command.run(%w[--help])
    assert_equal 2, @command.run(%w[ask --pid x])
  end
end
