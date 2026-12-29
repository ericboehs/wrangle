# frozen_string_literal: true

require "test_helper"

class AgentReplayTest < Minitest::Test
  class Clock
    attr_accessor :now

    def initialize = @now = 0.0
    def advance(seconds) = @now += seconds
  end

  class Session
    attr_accessor :front, :site, :held, :stopping, :pending, :run, :tool_runs, :steps, :asks, :done, :done_confirmed,
                  :failed, :handover, :pinned, :last_tick, :blocked, :replay

    def initialize(name:)
      @front = %w[Safari com.apple.Safari]
      @site = "github.com"
      @held = false
      @stopping = false
      @tool_runs = []
      @steps = []
      @asks = []
      @run = Wrangle::AgentRun.new(said: name, pins: [%w[Safari com.apple.Safari]], asks: true)
      @run.replay!
      @run.granted = ["https://github.com/settings/billing"]
    end

    def replay_run = @run
    def replay_pending = @pending
    def replay_held? = @held
    def replay_stopping? = @stopping
    def replay_takeover_blocked(_reason = nil) = @blocked

    def replay_read(token)
      @replay.read_finished(token, { front: @front, site: @site })
    end

    def replay_emit_step(text) = @steps << text
    def replay_ask(pending, _replay) = @asks << pending
    def replay_pin_front = @pinned = true

    def replay_start_tool(token, args)
      @tool_runs << [token, args]
    end

    def replay_schedule(token, _delay)
      @last_tick = token
    end

    def replay_done(text:, confirmed: true)
      @done = text
      @done_confirmed = confirmed
    end

    def replay_failed(reason) = @failed = reason
    def replay_route?(_routine) = false
    def replay_handover(prompt) = @handover = prompt
  end

  def setup
    super
    @clock = Clock.new
  end

  def entry(step, app: "Safari", bundle: "com.apple.Safari", site: "github.com")
    { "step" => step, "app" => app, "bundle" => bundle, "site" => site }
  end

  def routine(steps, ending: { "app" => "Safari", "bundle" => "com.apple.Safari", "site" => "github.com" })
    { "name" => "go to billing", "request" => "Open billing", "steps" => steps, "end" => ending }
  end

  def replay(steps, ending: nil, name: "go to billing", front: nil, site: nil, held: false)
    @session = Session.new(name:)
    @session.front = front if front
    @session.site = site if site
    @session.held = held
    data = ending ? routine(steps, ending:) : routine(steps)
    @replay = Wrangle::AgentReplay.new(@session, id: 7, name:, routine: data, wait: 8, poll: 0.05,
                                                 clock: -> { @clock.now })
    @session.replay = @replay
    @replay.start
    @replay
  end

  def ran(step, app: "Safari", bundle: "com.apple.Safari", site: "github.com")
    @session.run.ran << { "step" => step, "app" => app, "bundle" => bundle, "site" => site,
                          "said" => true, "changed" => true }
  end

  def tool_step = JSON.parse(@session.tool_runs.last[1][1])

  def click(says) = { "action" => "click", "says" => says, "wait" => 0.2 }
  def open(url) = { "action" => "open", "url" => url }

  def test_runs_each_step_through_the_replay_step_verb_and_checks_the_end
    replay([entry(open("https://github.com/settings/billing"), app: "browser", bundle: "", site: ""),
            entry(click("Save"))])
    assert_equal ["Replay: Open https://github.com/settings/billing"], @session.steps
    assert_equal ["replay-step", JSON.generate(open("https://github.com/settings/billing"))],
                 @session.tool_runs.last[1]
    assert_equal "https://github.com/settings/billing", tool_step["url"]
    ran(open("https://github.com/settings/billing"))
    @replay.tool_finished("", "", 0)
    assert_equal ["Replay: Open https://github.com/settings/billing", "Replay: Click “Save”"], @session.steps
    ran(click("Save"))
    @replay.tool_finished("", "", 0)
    assert_equal "Done.", @session.done
    assert_nil @session.failed
    assert_nil @session.handover
  end

  def test_polling_is_two_tenths_of_a_second
    assert_in_delta 0.2, Wrangle::AgentReplay::POLL
  end

  def test_exit_7_retries_within_its_time_and_then_does_not_fit
    replay([entry(click("Save"))])
    @replay.tool_finished("", "not found", 7)
    assert_equal 1, @session.tool_runs.size
    @clock.advance(0.05)
    @replay.tick(@session.last_tick)
    assert_equal 2, @session.tool_runs.size
    @replay.tool_finished("", "not found", 7)
    @clock.advance(8)
    @replay.tick(@session.last_tick)
    assert_equal 2, @session.tool_runs.size
    assert_nil @session.failed
    assert_match(/step 1 did not fit/, @session.handover)
  end

  def test_exit_7_succeeds_on_retry_within_time
    replay([entry(open("https://github.com"))])
    @replay.tool_finished("", "not found", 7)
    @clock.advance(0.05)
    @replay.tick(@session.last_tick)
    assert_equal 2, @session.tool_runs.size
    ran(open("https://github.com"))
    @replay.tool_finished("", "", 0)
    assert_equal "Done.", @session.done
  end

  def test_nothing_but_exit_7_retries_and_unsafe_failures_never_hand_over
    [9, nil, 143, 2, 1].each do |code|
      replay([entry(open("https://github.com"))])
      @replay.tool_finished("", "Blocked: no", code)
      assert_equal 1, @session.tool_runs.size, "code #{code.inspect}"
      assert_nil @session.handover, "code #{code.inspect}"
      assert_match(/Stopped/, @session.failed, "code #{code.inspect}")
    end
  end

  def test_exit_5_and_8_hand_over_when_nothing_was_pressed
    replay([entry(open("https://github.com"))])
    @replay.tool_finished("", "nothing was clicked", 8)
    assert_nil @session.failed
    assert_match(/did not fit/, @session.handover)
    ["a menu or prompt is open; nothing was chosen",
     "No single player to play; nothing pressed",
     "Bring one YouTube video to the front; nothing pressed.",
     "the system dialog you said yes to is gone; nothing was sent"].each do |line|
      replay([entry(open("https://github.com"))])
      @replay.tool_finished("", line, 5)
      assert_nil @session.failed, line
      assert_match(/did not fit/, @session.handover, line)
    end
  end

  def test_a_correction_does_not_turn_a_failed_press_into_a_handover
    ["clicked once, then stopped: moved; nothing was clicked",
     "clicked, but what is there changed meanwhile"].each do |line|
      replay([entry(click("Save"))])
      @replay.corrected("no, the other one")
      @replay.tool_finished("", line, 5)
      assert_nil @session.handover, line
      assert_match(/Stopped/, @session.failed, line)
    end
    replay([entry(click("Save"))])
    @replay.corrected
    @replay.tool_finished("", "a menu or prompt is open; nothing was chosen", 5)
    assert_match(/did not fit/, @session.handover)
    replay([entry(click("Save"))])
    @replay.corrected
    @replay.tool_finished("", Wrangle::AgentReplay::MOVING, 5)
    assert_match(/corrected/, @session.handover)
  end

  def test_a_type_step_never_hands_over_on_exit_five
    type = entry({ "action" => "type", "text" => "hello" }, app: "Notes", bundle: "com.apple.Notes", site: "")
    [false, true].each do |corrected|
      replay([type], front: %w[Notes com.apple.Notes], site: "")
      @replay.corrected if corrected
      @replay.tool_finished("", "nothing was pressed: a menu is open, and keys would pick in it unseen", 5)
      assert_nil @session.handover
      assert_match(/Stopped/, @session.failed)
    end
  end

  def test_copied_and_selected_do_not_count_as_nothing_done
    ["nothing was copied: no text is selected, or the app does not copy it",
     "that text is not on the screen; nothing was selected",
     "that text is on a link, a button or something unreadable; nothing was selected"].each do |line|
      replay([entry(click("Save"))])
      @replay.tool_finished("", line, 5)
      assert_nil @session.handover, line
      assert_match(/Stopped/, @session.failed, line)
    end
  end

  def test_a_page_that_still_moves_is_tried_again_only_within_its_time
    moving = "what is under the pointer changed; nothing was clicked"
    replay([entry(click("Save"))])
    @replay.tool_finished("", moving, 5)
    assert_nil @session.handover
    @clock.advance(0.2)
    @replay.tick(@session.last_tick)
    assert_equal 2, @session.tool_runs.size
    @clock.advance(9)
    @replay.tool_finished("", moving, 5)
    assert_match(/did not fit/, @session.handover)
    replay([entry(click("Save"))])
    @replay.tool_finished("", "clicked once, then stopped: #{moving}", 5)
    assert_match(/Stopped/, @session.failed)
  end

  def test_a_page_not_on_the_saved_host_is_tried_again_like_moving
    moved = "the page is not on github.com any more; nothing was clicked"
    replay([entry(click("Save"))])
    @replay.tool_finished("", moved, 5)
    assert_nil @session.handover
    @clock.advance(0.2)
    @replay.tick(@session.last_tick)
    assert_equal 2, @session.tool_runs.size
    @clock.advance(9)
    @replay.tool_finished("", moved, 5)
    assert_match(/did not fit/, @session.handover)
    replay([entry(click("Save"))])
    @replay.tool_finished("", "the page is not on github.com any more", 5)
    assert_nil @session.handover
    assert_match(/Stopped/, @session.failed)
  end

  def test_exit_5_stops_unless_the_last_stderr_line_plainly_says_nothing_was_done
    ["no picture: disk full", "clicked, but what is there changed meanwhile",
     "clicked once, then stopped: moved; nothing was clicked",
     "the system dialog changed or went away; nothing more was clicked",
     "Blocked: a password field has the keyboard; wrangle does not type there"].each do |line|
      replay([entry(open("https://github.com"))])
      @replay.tool_finished("", line, 5)
      assert_nil @session.handover, line
      assert_match(/Stopped/, @session.failed, line)
    end
    replay([entry(open("https://github.com"))])
    @replay.tool_finished("step 1 ok\n  1. \"nothing was clicked\" at 1,2\n",
                          "icons [[\"nothing was clicked\",1,2]]\nno picture: disk full\n", 5)
    assert_nil @session.handover
    assert_match(/Stopped/, @session.failed)
  end

  def test_an_end_without_a_site_is_not_held_against_the_page
    replay([entry(click("Save"))])
    @replay.instance_variable_set(:@ending, { "app" => "Safari", "bundle" => "com.apple.Safari", "site" => "" })
    assert @replay.send(:end_fits?, %w[Safari com.apple.Safari], "github.com")
    refute @replay.send(:end_fits?, %w[Notes com.apple.Notes], "")
  end

  def test_summary_returns_only_the_first_useful_line_shortened_and_visible
    replay([entry(click("Save"))])
    assert_equal "step 1 click ok", @replay.send(:summary, "", "step 1 click ok\n  1. \"Delete\" at 1,2\n")
    assert_equal "step failed", @replay.send(:summary, "", "  1. \"Delete\"\n  2. \"Save\"\n", "step failed")
    long = @replay.send(:summary, "#{"x" * 300}\n", "")
    assert_equal 200, long.length
    assert_equal "bad \\u{7} line", @replay.send(:summary, "bad \u0007 line\n", "")
  end

  def test_a_takeover_blocked_by_time_or_a_gone_agent_fails_with_the_reason
    ["Agent timed out after 30 seconds", "The agent stopped"].each do |reason|
      replay([entry(click("Save"))], front: %w[Notes com.apple.Notes])
      @session.blocked = reason
      @replay.corrected
      assert_equal reason, @session.failed
      assert_nil @session.handover
      assert_equal ["https://github.com/settings/billing"], @session.run.granted
    end
  end

  def test_a_correction_with_words_goes_into_the_handover_prompt
    replay([entry(click("Save"))], front: %w[Notes com.apple.Notes])
    @replay.corrected("no, the other one")
    assert_includes @session.handover,
                    "The user then said (spoken, may be misheard): no, the other one  Follow that first."
  end

  def test_an_unknown_read_does_not_fit_until_the_deadline
    replay([entry(click("Save"))], front: %w[Notes com.apple.Notes])
    token = Object.new
    @replay.instance_variable_set(:@reading, :step)
    @replay.instance_variable_set(:@read_token, token)
    @replay.read_finished(token, nil)
    assert_empty @session.tool_runs
    @clock.advance(8)
    @replay.tick(@session.last_tick)
    assert_match(/did not fit/, @session.handover)
  end

  def test_a_no_fails_and_never_hands_over
    replay([entry(open("https://github.com"))])

    @session.pending = { "from" => 0, "question" => "Let the agent do this in Safari?",
                         "detail" => "Click “Send”\nWhy ask: the label may send, delete or buy", "digest" => "d" }
    @replay.tool_finished("", "", 4)
    assert_equal 1, @session.asks.size
    @replay.answered(false)
    assert_match(/said no/, @session.failed)
    assert_nil @session.handover
    assert_equal 1, @session.tool_runs.size
  end

  def test_a_yes_runs_the_same_step_once_more
    replay([entry(open("https://github.com"))])
    @session.pending = { "from" => 0, "question" => "q", "detail" => "d", "digest" => "d" }
    @replay.tool_finished("", "", 4)
    @clock.advance(1)
    @replay.answered(true)
    assert_equal 2, @session.tool_runs.size
    assert_equal @session.tool_runs[0][1], @session.tool_runs[1][1]
    assert_equal 1, @session.steps.size
  end

  def test_the_wrong_site_polls_and_then_hands_over_with_the_saved_data
    steps = [entry(open("https://github.com")),
             entry(click("Save"))]
    replay(steps)
    ran(open("https://github.com"))
    @session.site = "gitlab.com"
    @replay.tool_finished("", "", 0)
    assert_equal 1, @session.tool_runs.size
    refute_nil @session.last_tick
    @clock.advance(8)
    @replay.tick(@session.last_tick)
    assert_equal_takeover(steps)
  end

  def assert_equal_takeover(steps)
    assert_nil @session.failed
    prompt = @session.handover
    assert_includes prompt, "go to billing"
    assert_includes prompt, "Open billing"
    assert_includes prompt, JSON.generate(steps)
    assert_includes prompt, "do not do again"
    assert_match(/expected Safari at github.com, saw Safari at gitlab.com/, prompt)
    assert_equal [], @session.run.granted
    refute_predicate @session.run, :replay?
    assert @session.pinned
  end

  def test_an_end_that_does_not_match_is_said_in_done
    replay([entry(open("https://github.com"))])
    ran(open("https://github.com"))
    @session.site = "gitlab.com"
    @replay.tool_finished("", "", 0)
    @clock.advance(8)
    @replay.tick(@session.last_tick)
    assert_match(/could not confirm/, @session.done)
    assert_equal false, @session.done_confirmed
    assert_includes @session.done, "gitlab.com"
    assert_nil @session.failed
    assert_nil @session.handover
  end

  def test_www_is_ignored_for_sites_and_the_front_app_must_match
    replay([entry(click("Save"))])
    @session.front = %w[Safari com.apple.Safari]
    @session.site = "www.github.com"
    assert_equal 1, @session.tool_runs.size
    replay([entry(click("Save"), app: "Safari", bundle: "com.apple.Safari")],
           front: %w[Notes com.apple.Notes], site: "")
    @clock.advance(8)
    @replay.tick(@session.last_tick)
    assert_match(/expected Safari at github.com, saw Notes/, @session.handover)
  end

  def test_hold_pauses_and_a_correction_hands_over
    replay([entry(click("Save"))], held: true)
    assert_empty @session.tool_runs
    refute_nil @session.last_tick
    @session.held = false
    @clock.advance(0.05)
    @replay.tick(@session.last_tick)
    assert_equal 1, @session.tool_runs.size
    @replay.corrected
    @replay.tool_finished("", "", 0)
    assert_match(/corrected/, @session.handover)
    assert_nil @session.failed
  end

  def test_a_correction_while_polling_hands_over_at_once
    replay([entry(click("Save"))], front: %w[Notes com.apple.Notes])
    @replay.corrected
    assert_match(/corrected/, @session.handover)
  end

  def test_a_correction_after_a_failure_still_fails_closed
    replay([entry(click("Save"))])
    @replay.corrected
    @replay.tool_finished("", "", 9)
    assert_nil @session.handover
    assert_match(/Stopped/, @session.failed)
  end

  def test_stopping_ignores_late_tool_results
    replay([entry(click("Save"))])
    @session.stopping = true
    @replay.tool_finished("", "", 0)
    assert_nil @session.done
    assert_nil @session.failed
    assert_nil @session.handover
  end
end
