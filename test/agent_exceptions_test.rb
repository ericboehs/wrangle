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

  def test_a_lookup_the_way_it_is_really_said
    ["Alright, look up online how Black-Eyed Peas really got their name and then type it in notes for me",
     "Okay so google the peas", "I want you to search for peas", "Can you find out how peas grow?"].each do |said|
      assert_empty guard(said).checked("open #{SEARCH}how+did+peas+get+their+name%3F").first.asks, said
    end
    ["click the search field with peas", "peas, don't look it up"].each do |said|
      refute_empty guard(said).checked("open #{SEARCH}peas").first.asks, said
    end
  end

  def test_cleared_text_can_be_brought_back
    ["Alright, select all delete.", "delete everything", "Clear all of the text please"].each do |said|
      step = guard(said).checked("press cmd+a then press forward delete").last
      assert_empty step.asks, said
      assert_equal "BackSpace", step.step["key"]
    end
    refute_empty guard("delete everything in the folder").checked(CLEAR).last.asks
    keys = ->(mac) { Wrangle::Instant.new(here: mac, mac:).steps("press delete").first["key"] }
    assert_equal %w[BackSpace Delete], [keys.call(true), keys.call(false)]
  end

  def test_a_lookup_taken_back_or_of_his_own_things_asks
    ["look up peas\ndon't look it up", "look up peas\nno, don't google peas", "no need to google peas",
     "look up peas\nactually write a poem instead", "search my notes for peas", "search this page for peas",
     "find out if peas are in my mail", "write about peas without searching on the web"].each do |said|
      refute_empty guard(said).checked("open #{SEARCH}peas").first.asks, said
    end
    ["look up peas\nmake it short", "search online for peas and type it in my notes",
     "look up flowers\nactually look up peas"].each do |said|
      assert_empty guard(said).checked("open #{SEARCH}peas").first.asks, said
    end
  end

  def test_no_code_or_password_goes_along
    %w[123+456 123-456 1+2+3+4+5+6 48213 passwords].each do |code|
      refute_empty guard("look up peas").checked("open #{SEARCH}peas+#{code}").first.asks, code
    end
    assert_empty guard("look up peas in 73301").checked("open #{SEARCH}peas+73301").first.asks
    assert_empty guard("look up peas").checked("open #{SEARCH}peas+2026").first.asks
  end

  def test_one_clear_for_each_time_he_says_it
    twice = "press cmd+a then press delete then press cmd+a then press delete"
    assert_equal([false, false, false, true], guard("select all delete").checked(twice).map { _1.asks.any? })
    after_click = 'press cmd+a then click "Will" then press cmd+a then press delete'
    refute_empty guard("select all delete").checked(after_click).last.asks

    run = Wrangle::AgentRun.new(pins: [["Notes", ""]], said: "select all delete", asks: true)
    act = lambda do |request|
      mac = ->(_) { ["", "", Struct.new(:exitstatus, :success?).new(0, true)] }
      result = nil
      capture_io do
        result = Wrangle::AgentTool.new(run:, shot: "unused", guard: -> { guard(run.said, run:) }, mac:).run(request)
      end
      result
    end
    assert_equal [0, 0], [act.call("select all"), act.call("press delete")]
    assert_equal [0, 4], [act.call("select all"), act.call("press delete")]
    assert_equal 1, JSON.parse(run.hand_over(held: false))["cleared"]
    run.correct("select all delete")
    assert_equal [0, 0], [act.call("select all"), act.call("press delete")]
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
