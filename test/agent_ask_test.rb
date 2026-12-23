# frozen_string_literal: true

require "test_helper"

class AgentAskTest < Minitest::Test
  SESSIONS = [
    { "name" => "Botsun Builder", "pid" => 11, "status" => "idle" },
    { "name" => "Wrangler", "pid" => 22, "status" => "tool:bash" },
    { "name" => "Chicken Door Tamer", "pid" => 33, "status" => "idle" }
  ].freeze

  def parse(text, sessions = SESSIONS) = Wrangle::AgentAsk.parse(text, sessions)

  def asked(text, sessions = SESSIONS)
    kind, row, words = parse(text, sessions)
    [kind, row && row["name"], words]
  end

  def test_names_match_whole_in_part_in_any_case_and_with_one_slip
    assert_equal [:ask, "Botsun Builder", "what broke the build"], asked("ask Builder what broke the build")
    assert_equal [:ask, "Botsun Builder", "what broke the build"], asked("Ask botsun builder what broke the build?")
    assert_equal [:ask, "Botsun Builder", "what broke"], asked("ask Botson Builder what broke")
    assert_equal [:ask, "Botsun Builder", "what broke"], asked("ask Bilder what broke")
    assert_equal [:ask, "Botsun Builder", "what broke"], asked("ask the builder what broke")
    assert_equal [:ask, "Wrangler", "run the tests"], asked("tell Wrangler to run the tests.")
    assert_equal [:ask, "Wrangler", "run the tests"], asked("tell wrangler, to run the tests")
    assert_equal [:ask, "Wrangler", "Run the tests"], asked("tell Wrangler: Run the tests")
    assert_equal [:ask, "Wrangler", "how it is going"], asked("ask Wrangle how it is going")
    assert_equal [:ask, "Chicken Door Tamer", "close the door"], asked("tell chicken door to close the door")
    assert_equal [:ask, "Botsun Builder", "hi"], asked("ask BotsunBuilder hi")
    assert_equal [:ask, "Wrangler", "anything"], asked("ask agent Wrangler anything")
  end

  def test_several_or_none_are_said_never_guessed
    two = SESSIONS + [{ "name" => "Builder Bot", "pid" => 44, "status" => "idle" }]
    kind, message = parse("ask Builder what broke", two)
    assert_equal :unclear, kind
    assert_match(/“Builder” could be one of these\nAgents: Botsun Builder, Builder Bot; say the full name/, message)
    same = SESSIONS + [{ "name" => "Wrangler", "pid" => 55, "status" => "idle" }]
    assert_equal :unclear, parse("ask Wrangler hi", same).first
    assert_equal [:ask, "Botsun Builder", "hi"], asked("ask Botsun Builder hi", two)
    kind, message = parse("ask my agent Zebra what is up")
    assert_equal :unclear, kind
    assert_match(/“Zebra what” is not a live agent\nAgents: Botsun Builder, Wrangler/, message)
    assert_match(/No agents are running/, parse("ask agent Zebra hi", []).last)
  end

  def test_plain_requests_that_name_no_agent_are_left_alone
    assert_nil parse("ask Safari to open github")
    assert_nil parse("tell me a joke")
    assert_nil parse("ask the weather for tomorrow")
    assert_nil parse("ask what time it is")
    assert_nil parse("ask Wrangler")
    assert_nil parse("next tab")
    assert_nil parse("ask Builder what broke", [])
  end

  def test_listing_and_broadcasts
    ["ask my agents who is busy", "which agents are running", "Which agents are running?", "list my agents",
     "what are my agents doing", "show the agents", "are any of my agents busy"].each do |text|
      assert_equal [:list], parse(text), text
      assert Wrangle::AgentAsk.candidate?(text), text
    end
    assert_equal [:broadcast], parse("ask my agents to run the tests")
    assert_equal [:broadcast], parse("tell my agents to stop")
    assert_equal [:broadcast], parse("tell all of my agents to stop")
    assert_nil parse("show me the agents tab")
    assert_nil parse("open my agents folder in Finder")
    assert_nil parse("my agents folder in Finder")
    assert_nil parse("show the agents tab")
    refute Wrangle::AgentAsk.candidate?("next tab")
    assert Wrangle::AgentAsk.candidate?("ask Builder hi")
  end

  def test_the_addressee_of_a_request_shaped_for_an_agent
    assert_equal "Zebra", Wrangle::AgentAsk.addressee("ask Zebra what broke")
    assert_equal "zed", Wrangle::AgentAsk.addressee("tell the agent zed to stop")
    assert_nil Wrangle::AgentAsk.addressee("ask the weather for tomorrow")
    assert_nil Wrangle::AgentAsk.addressee("tell me a joke")
    assert_nil Wrangle::AgentAsk.addressee("tell Safari to open apple.com")
    assert_equal "Zed", Wrangle::AgentAsk.addressee("tell the agent Zed to stop")
    assert_nil Wrangle::AgentAsk.addressee("ask Zebra")
    assert_nil Wrangle::AgentAsk.addressee("next tab")
  end

  def test_tell_an_app_to_do_something_is_not_for_a_session_named_in_part_after_it
    sessions = SESSIONS + [{ "name" => "Safari Notes", "pid" => 55, "status" => "idle" }]
    app = ->(name) { name == "Safari" }
    assert_nil Wrangle::AgentAsk.parse("tell Safari to open apple.com", sessions, app: app)
    kind, row, words = Wrangle::AgentAsk.parse("tell Safari Notes to open apple.com", sessions, app: app)
    assert_equal [:ask, "Safari Notes", "open apple.com"], [kind, row["name"], words]
    assert_equal "Safari Notes", Wrangle::AgentAsk.parse("ask Safari what is open", sessions, app: app)[1]["name"]
    assert_equal "Safari Notes", Wrangle::AgentAsk.parse("tell agent Safari to stop", sessions, app: app)[1]["name"]
    builder = Wrangle::AgentAsk.parse("tell Builder to run the tests", sessions, app: app)
    assert_equal "Botsun Builder", builder[1]["name"]
    assert_equal [:ask, "Botsun Builder", "run the tests"], asked("tell Builder to run the tests")
  end

  def test_a_near_name_is_a_slip_of_a_live_one
    assert Wrangle::AgentNames.near?("Wrnglrr", SESSIONS)
    refute Wrangle::AgentNames.near?("Google", SESSIONS)
    refute Wrangle::AgentNames.near?("Mom", SESSIONS)
    assert Wrangle::AgentNames.explicit?("ask agent Zebra hi")
    refute Wrangle::AgentNames.explicit?("ask Zebra hi")
  end

  def test_one_slip_at_most
    assert Wrangle::AgentAsk.close?("wrangler", "wrangle")
    assert Wrangle::AgentAsk.close?("builder", "biulder")
    refute Wrangle::AgentAsk.close?("builder", "bolder2")
    refute Wrangle::AgentAsk.close?("bot", "bat")
  end

  STATUS = "What's your status?"

  def natural(text, sessions = SESSIONS, app: ->(_) { false })
    kind, row, words = Wrangle::AgentAsk.parse(text, sessions, app: app)
    [kind, row && row["name"], words]
  end

  def test_fillers_before_ask_or_tell
    assert_equal [:ask, "Botsun Builder", "what broke"], natural("hey, ask Builder what broke")
    assert_equal [:ask, "Wrangler", "run the tests"], natural("could you tell Wrangler to run the tests")
    assert_equal [:ask, "Wrangler", "hi"], natural("ok so um ask Wrangler hi")
    assert_equal [:ask, "Botsun Builder", "hi"], natural("Wrangler, ask Builder hi")
    ["please ask Builder hi", "Can you ask Builder hi", "would you ask Builder hi", "okay ask Builder hi"].each do |t|
      assert_equal [:ask, "Botsun Builder", "hi"], natural(t), t
      assert Wrangle::AgentAsk.candidate?(t), t
    end
    assert_nil parse("hey ask Zebra hi")
    assert_nil parse("hey tell me a joke")
  end

  def test_status_forms_naming_a_live_session_ask_it
    ["what's Builder's status?", "what is Botsun Builder status", "what is Wrangler doing", "what's Builder up to",
     "what's Builder working on", "status of Wrangler", "what's the status of Builder", "Wrangler status",
     "Builder's status update", "how's Builder doing", "how is Wrangler going", "check on Wrangler",
     "check in with Builder", "get a status update from Wrangler", "give me a status on Builder",
     "go to Botsun Builder and ask it for a status update", "open Wrangler and ask for a status",
     "switch to Builder and ask it for its status", "hey, what's Wrangler doing", "ask Builder for a status update",
     "tell Wrangler for a status update", "ask Builder for status"].each do |text|
      kind, _name, words = natural(text)
      assert_equal [:ask, STATUS], [kind, words], text
      assert Wrangle::AgentAsk.candidate?(text), text
    end
    assert_equal [:ask, "Wrangler", "what broke"], natural("switch to Wrangler and ask it what broke")
  end

  def test_status_forms_that_name_no_live_session_route_as_before
    notes = SESSIONS + [{ "name" => "Safari Notes", "pid" => 44 }]
    safari = ->(name) { name.casecmp?("safari") }
    assert_nil natural("check on Safari", notes, app: safari).first
    assert_nil natural("what's Safari doing", notes, app: safari).first
    assert_equal [:ask, "Safari Notes", STATUS], natural("what's Safari Notes doing", notes, app: safari)
    two = SESSIONS + [{ "name" => "Builder Bot", "pid" => 55 }]
    assert_nil natural("what's Builder doing", two).first
    ["open Botsun Builder", "what's the status of my build", "git status", "how's it going", "check on the oven",
     "what is the weather doing", "status of my order", "go to Safari and ask for a status"].each do |text|
      assert_nil natural(text).first, text
    end
    refute Wrangle::AgentAsk.candidate?("open Botsun Builder")
  end

  # The voice app decides in Swift which sentences to send here; both sides are checked against this list.
  def test_every_sentence_the_voice_app_sends_is_read_here
    path = File.join(__dir__, "fixtures", "voice_agent_sentences.txt")
    File.readlines(path, chomp: true).each { assert Wrangle::AgentAsk.candidate?(_1), _1 }
  end
end
