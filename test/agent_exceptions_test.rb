# frozen_string_literal: true

require "test_helper"

class AgentExceptionsTest < Minitest::Test
  SEARCH = "https://www.google.com/search?q="
  CLEAR = "press cmd+a then press Delete"

  def guard(said, front = "Notes", run: nil)
    Wrangle::AgentGuard.new(front:, spoken: said, run:, asks: true, browser: -> { ["Safari", "com.apple.Safari"] })
  end

  def test_search_only_for_a_requested_subject
    agent = guard("Look up online how black-eyed peas got their name and then type it in Notes")
    %w[www.google.com/search google.com/search duckduckgo.com/ www.bing.com/search].each do |engine|
      url = "https://#{engine}?q=how+did+black-eyed+peas+get+their+name"
      step = agent.checked("open #{url}").first
      assert_empty step.asks
      assert_equal url, step.step["url"]
    end
    %w[peas&x=y peas#x peas%23x peas%26x%3Dy peas%2526x peas%0A peas+www%2Eexample%2Eorg peas+a%40b.com
       peas+123456 peas+4111+1111+1111+1111 how+did+they+get+their+name].push("peas#{"a" * 117}").each do |query|
      refute_empty agent.checked("open #{SEARCH}#{query}").first.asks, query
    end
    %w[http://google.com/search https://google.com:443/search https://google.com.evil.org/search
       https://google.com/other https://google.com/search/].each do |url|
      refute_empty agent.checked("open #{url}?q=peas").first.asks, url
    end
    ["type peas", "don't search peas", "search flowers"].each do |said|
      refute_empty guard(said).checked("open #{SEARCH}peas").first.asks
    end
  end

  def test_search_budget_survives_calls_and_corrections
    run = Wrangle::AgentRun.new(pins: [["Notes", ""]], said: "write a note", asks: true)
    run.correct("find out about peas")
    4.times do |i|
      tool = Wrangle::AgentTool.new(run:, shot: "unused", guard: -> { guard(run.said, run:) },
                                    mac: ->(_) { ["", "", Struct.new(:exitstatus, :success?).new(0, true)] })
      capture_io { assert_equal(i < 3 ? 0 : 4, tool.run("open #{SEARCH}peas")) }
    end
    assert_equal 3, JSON.parse(run.hand_over(held: false))["searches"]
  end

  def test_clear_is_only_for_the_next_press_even_across_tool_calls
    run = Wrangle::AgentRun.new(pins: [["Notes", ""]], said: "select all delete", asks: true)
    sent = []
    mac = lambda do |args|
      sent << args
      ["", "", Struct.new(:exitstatus, :success?).new(0, true)]
    end
    act = lambda do |request|
      Wrangle::AgentTool.new(run:, shot: "unused", guard: -> { guard(run.said, run:) }, mac:).run(request)
    end
    assert_equal 0, act.call("select all")
    assert_equal 0, act.call("press backspace")
    assert_includes sent.last, "--clear-text"
    capture_io { assert_equal 4, act.call("press delete") }
    assert_includes sent.last, "--check-only"
    refute_includes sent.last, "--clear-text"
  end

  def test_only_explicit_clear_after_command_a_gets_a_live_focus_check
    ["Select all, delete.", "select everything and delete it", "clear the whole note",
     "select all erase"].each do |said|
      agent = guard(said)
      step = agent.checked(CLEAR).last
      assert_empty step.asks
      assert_includes agent.strict(step), "--clear-text"
      refute_empty agent.checked("select all then press right then press delete").last.asks
      refute_empty agent.checked('select all then type "new"').last.asks
      refute_empty agent.checked("select all then press shift+delete").last.asks
    end
    ["select all", "delete", "don't select all delete", "type select all delete"].each do |said|
      refute_empty guard(said).checked(CLEAR).last.asks
    end
    ["Mail", "Finder", "Messages", %w[Other com.apple.iChat]].each do |app|
      refute_empty guard("select all delete", app).checked(CLEAR).last.asks
    end
  end
end
