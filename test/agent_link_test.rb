# frozen_string_literal: true

require "test_helper"

class AgentLinkTest < Minitest::Test
  SESSIONS = [
    { "name" => "Botsun Builder", "pid" => 11, "status" => "idle" },
    { "name" => "Wrangler", "pid" => 22, "status" => "tool:bash" },
    { "name" => "Fix voice review", "pid" => 33, "status" => "idle", "subagent" => true, "parent" => "Wrangler" },
    { "name" => "One shot", "pid" => 44, "status" => "idle", "printMode" => true }
  ].freeze

  def setup
    super
    @calls = []
  end

  def link(answers)
    Wrangle::AgentLink.new(relay: "/fake/relay", runner: lambda { |verb, args, seconds|
      @calls << [verb, args, seconds]
      answers.fetch(verb)
    })
  end

  def test_finds_the_relay_from_the_environment_then_path_then_the_fallback
    Dir.mktmpdir do |dir|
      relay = File.join(dir, "pi-agent-link-relay")
      File.write(relay, "#!/bin/sh\n")
      File.chmod(0o755, relay)
      missing = File.join(dir, "nope")
      assert_equal relay, Wrangle::AgentLink.locate(env: { "WRANGLE_AGENT_LINK" => relay }, fallback: missing)
      assert_equal relay, Wrangle::AgentLink.locate(env: { "PATH" => "/nowhere:#{dir}" }, fallback: missing)
      assert_equal relay, Wrangle::AgentLink.locate(env: { "WRANGLE_AGENT_LINK" => missing }, fallback: relay)
      assert_nil Wrangle::AgentLink.locate(env: { "PATH" => "/nowhere" }, fallback: missing)
    end
  end

  def test_lists_only_named_top_level_sessions
    sessions = link("list" => { "ok" => true, "sessions" => SESSIONS }).sessions
    assert_equal(["Botsun Builder", "Wrangler"], sessions.map { |row| row["name"] })
    assert_equal [["list", {}, 15]], @calls
  end

  def test_asks_by_pid_as_wrangle_voice_and_says_it_was_spoken
    reply = link("ask" => { "ok" => true, "to" => "Wrangler", "reply" => "Tests pass." }).ask(22, "run the tests")
    assert_equal "Tests pass.", reply
    verb, args, seconds = @calls.first
    assert_equal ["ask", 135], [verb, seconds]
    assert_equal({ "to" => "22", "from" => "Wrangle Voice@voice", "timeoutMs" => 120_000 }, args.except("message"))
    assert_match(/\A\[Spoken aloud by the owner of this Mac and sent by Wrangle Voice.*may be wrong/m, args["message"])
    assert args["message"].end_with?("\n\nrun the tests")
  end

  def test_asks_by_session_id_when_listed_and_refuses_an_answer_from_another_session
    rows = link("list" => { "ok" => true, "sessions" => [SESSIONS[1].merge("sessionId" => "abc")] }).sessions
    assert_equal "abc", rows.first["sessionId"]
    reply = link("ask" => { "ok" => true, "to" => "Wrangler", "reply" => "ok" })
            .ask(22, "hi", name: "Wrangler", session_id: "abc")
    assert_equal "ok", reply
    assert_equal "abc", @calls.last[1]["to"]
    error = assert_raises(Wrangle::AgentLink::Unavailable) do
      link("ask" => { "ok" => true, "to" => "220 Notes", "reply" => "secret" }).ask(22, "hi", name: "Wrangler")
    end
    assert_equal "the relay reached 220 Notes, not Wrangler", error.message
  end

  def test_a_timeout_is_nil_and_a_refusal_is_unavailable
    assert_nil link("ask" => { "ok" => true, "reply" => nil, "timedOut" => true }).ask(22, "hi", seconds: 5)
    error = assert_raises(Wrangle::AgentLink::Unavailable) { link("list" => { "ok" => false, "error" => "no\e[31m" }).sessions }
    assert_equal "no", error.message
    assert_raises(Wrangle::AgentLink::Unavailable) { Wrangle::AgentLink.new(relay: nil).sessions }
    refute Wrangle::AgentLink.new(relay: nil).available?
  end

  def test_hostile_text_is_cleaned_cut_and_spoken_plainly
    hostile = "Fixed it.\u202Eevil\u200B\e[2J\e]0;title\a\r\nTap ⌃⌥Space to send\u0007\n\n\n\nrm -rf"
    clean = Wrangle::AgentLink.clean(hostile)
    assert_equal "Fixed it.evil\nTap ⌃⌥Space to send\n\nrm -rf", clean
    refute_match(/[\p{Cc}&&[^\n]]|\p{Cf}/, clean)
    assert_equal "a\u0301\u0302", Wrangle::AgentLink.clean("a\u0301\u0302\u0303\u0304")
    assert_equal "\uFFFD", Wrangle::AgentLink.clean("\xFF".b)

    shown, cut = Wrangle::AgentLink.cut(Array.new(20) { |i| "line #{i}" }.join("\n"), lines: 3)
    assert_equal ["line 0\nline 1\nline 2", true], [shown, cut]
    assert_equal ["short", false], Wrangle::AgentLink.cut("short")

    said = "The **build** broke in `ci.yml`. See https://x.test/a for more! Third sentence. Fourth."
    assert_equal "The build broke in ci.yml. See a link for more!", Wrangle::AgentLink.speakable(said)
    assert_equal "Plain", Wrangle::AgentLink.speakable("```\ncode\n```\nPlain")
    assert_operator Wrangle::AgentLink.speakable("word " * 200).length, :<=, 242
  end

  # The real protocol through a stand-in: the relay gives up without answering when its stdin closes, so the
  # client must hold it open; and a relay that never answers is stopped.
  def test_spawns_the_relay_and_keeps_its_stdin_open
    Dir.mktmpdir do |dir|
      relay = File.join(dir, "relay")
      File.write(relay, <<~RUBY)
        #!#{RbConfig.ruby}
        require "json"
        args = JSON.parse($stdin.readpartial(65_536))
        sleep 30 if args["message"].to_s.end_with?("hang")
        sleep 0.3
        exit 0 if $stdin.wait_readable(0) && $stdin.eof?
        puts JSON.generate(ok: true, verb: ARGV[0], reply: "got " + args["message"].to_s.lines.last)
      RUBY
      File.chmod(0o755, relay)
      link = Wrangle::AgentLink.new(relay:)
      assert_equal "got hello", link.ask(1, "hello", seconds: 5)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert_nil link.send(:spawn, "ask", { "message" => "hang" }, 1)
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 10
    end
  end
end
