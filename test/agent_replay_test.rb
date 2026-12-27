# frozen_string_literal: true

require "test_helper"

class AgentReplayTest < Minitest::Test
  class Clock
    attr_accessor :now

    def initialize = @now = 0.0
    def advance(seconds) = @now += seconds
  end

  class Session
    attr_accessor :front, :site, :held, :stopping, :pending, :run, :tool_runs, :steps, :asks, :done, :failed,
                  :handover, :pinned, :last_tick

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
    def replay_front = @front
    def replay_site = @site
    def replay_emit_step(text) = @steps << text
    def replay_ask(pending, _replay) = @asks << pending
    def replay_pin_front = @pinned = true

    def replay_start_tool(token, args)
      @tool_runs << [token, args]
    end

    def replay_schedule(token, _delay)
      @last_tick = token
    end

    def replay_done(text:) = @done = text
    def replay_failed(reason) = @failed = reason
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
    [5, 8].each do |code|
      replay([entry(open("https://github.com"))])
      @replay.tool_finished("", "nothing was clicked", code)
      assert_nil @session.failed, "code #{code}"
      assert_match(/did not fit/, @session.handover, "code #{code}")
    end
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
