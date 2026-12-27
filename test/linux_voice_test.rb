# frozen_string_literal: true

require "test_helper"

# Wrangle Voice on Linux with the microphone, panel, keys, desktop and `wrangle do` replaced.
class LinuxVoiceTest < Minitest::Test
  class Hud
    attr_reader :said

    def initialize = @said = []
    def show(style, title, detail: "", hint: "") = @said << [style, title, detail, hint]
    def hide(wait: false) = @said << [:hide, wait]
    def last = @said.last
  end

  class Ears
    attr_reader :calls
    attr_accessor :text

    def initialize = @calls = []
    def record = @calls << :record
    def cancel = @calls << :cancel

    def heard
      @calls << :heard
      @text
    end
  end

  class Keys
    attr_reader :bound

    def initialize = @bound = false
    def bind = @bound = true
    def unbind = @bound = false
  end

  class Runner
    attr_reader :calls, :stopped
    attr_accessor :replies

    def initialize
      @calls = []
      @replies = []
      @stopped = 0
    end

    # As LinuxVoiceRunner: nothing starts once the run is no longer wanted.
    def call(args, expected: nil, live: -> { true })
      return ["stopped", 1] unless live.call

      @calls << [args, expected]
      reply = @replies.shift
      reply.respond_to?(:call) ? reply.call : reply
    end

    def stop = @stopped += 1
  end

  FRONT = { "address" => "0x1", "class" => "com.mitchellh.ghostty", "title" => "~" }.freeze
  NEW_TAB = '[{"action":"key","key":"ctrl+t"}]'
  DELETE = '[{"action":"click","says":"Delete"}]'

  def setup
    super
    @hud = Hud.new
    @ears = Ears.new
    @keys = Keys.new
    @runner = Runner.new
    @timers = []
    @now = 100.0
    @front = FRONT
    @voice = voice
  end

  def voice(**)
    Wrangle::LinuxVoice.new(hud: @hud, ears: @ears, escape: @keys, desktop:, runner: @runner,
                            job: lambda(&:call), timer: ->(seconds, fire) { @timers << [seconds, fire] },
                            clock: -> { @now }, **)
  end

  def desktop
    test = self
    Object.new.tap { |d| d.define_singleton_method(:front) { test.instance_variable_get(:@front) } }
  end

  def tap_key
    @voice.handle(:toggle)
    @voice.drain
  end

  def test_a_phone_request_never_previews_or_runs
    @ears.text = "On my iPhone mini, open Settings."
    tap_key
    tap_key
    assert_empty @runner.calls
    assert_equal [:failure, "Wrangle can’t use the iPhone mini yet.", "", ""], @hud.last
  end

  def test_a_tap_listens_and_the_next_runs_a_plain_request_at_once
    tap_key
    assert_equal :listening, @voice.state
    assert_equal [:listening, "Listening…", "", "Tap Ctrl+Alt+Space to send  ·  esc to cancel"], @hud.last
    assert @keys.bound, "esc cancels while listening"
    assert_equal [60], @timers.map(&:first)

    @ears.text = "New tab."
    @runner.replies = [[NEW_TAB, 0], ["step 1 key \"ctrl+t\" ok", 0]]
    tap_key

    assert_equal [%w[record heard], [["New tab", "--front", "--dry-run"], nil],
                  [["New tab", "--front", "--window", "0x1"], NEW_TAB]],
                 [@ears.calls.map(&:to_s), *@runner.calls]
    assert_includes @hud.said, [:working, "New tab", "Running…", ""]
    assert_equal [:done, "Press Ctrl-T", "", ""], @hud.last
    refute @keys.bound
    assert_equal :idle, @voice.state
    assert_equal 4, @timers.last.first
  end

  # Linux has no spoken answers or corrections: a tap sends one sentence, and a tap answers any question.
  def test_filler_is_a_silent_tap_but_labels_and_words_to_type_reach_the_preview
    table = JSON.parse(File.read(File.join(__dir__, "fixtures/voice_filler.json")))
    table.fetch("drop").each do |text|
      @ears.text = text
      tap_key
      tap_key
      assert_empty @runner.calls, text
      assert_equal [:hide, false], @hud.last, text
      assert_equal :idle, @voice.state
    end
    table.values_at("keep", "type", "controls").flatten.each do |text|
      @ears.text = text
      @runner.replies = [["not understood", 2]]
      tap_key
      tap_key
      assert_equal [[text, "--front", "--dry-run"], nil], @runner.calls.shift, text
    end
  end

  def test_a_risky_plan_asks_and_a_tap_is_yes
    @ears.text = "Click delete."
    @runner.replies = [[DELETE, 0], ["step 1 click \"Delete\" ok at 10,20", 0]]
    tap_key
    tap_key

    assert_equal :confirming, @voice.state
    assert_equal [:ask, "Click “Delete”", "In Ghostty", "Tap Ctrl+Alt+Space to do it  ·  esc to cancel"], @hud.last
    assert @keys.bound
    assert_equal 1, @runner.calls.length

    @now += 3
    tap_key
    assert_equal [["Click delete", "--front", "--window", "0x1"], DELETE], @runner.calls.last
    assert_includes @hud.said, [:hide, true], "the panel is out of the picture a click reads"
    assert_equal [:done, "Click “Delete”", "", ""], @hud.last
  end

  def test_esc_or_the_clock_says_no
    @ears.text = "Click delete"
    @runner.replies = [[DELETE, 0]]
    tap_key
    tap_key
    @voice.handle(:escape)
    assert_equal :idle, @voice.state
    assert_equal [:hide, false], @hud.last

    @runner.replies = [[DELETE, 0]]
    tap_key
    tap_key
    @timers.last.last.call
    @voice.drain
    assert_equal :idle, @voice.state
    assert_equal 2, @runner.calls.length, "nothing ran"

    @runner.replies = [[DELETE, 0]]
    tap_key
    tap_key
    @now += 9
    tap_key
    assert_equal 3, @runner.calls.length, "a tap after the question expired does nothing"
  end

  # A tap that comes right after the question was meant to talk again, not to say yes.
  def test_a_tap_right_after_the_question_is_not_a_yes
    @ears.text = "Click delete."
    @runner.replies = [[DELETE, 0], ["step 1 click \"Delete\" ok at 10,20", 0]]
    tap_key
    tap_key
    @now += 0.3
    tap_key
    assert_equal :confirming, @voice.state
    assert_equal 1, @runner.calls.length
    @now += 0.5
    tap_key
    assert_equal 2, @runner.calls.length
  end

  def queued_jobs
    @jobs = []
    @voice = voice(job: ->(work) { @jobs << work })
  end

  def run_job
    @jobs.shift.call
    @voice.drain
  end

  # Stopped while voxtype still transcribes: that is cancelled too, so its words never come back.
  def test_a_stop_while_hearing_cancels_the_transcription
    queued_jobs
    tap_key
    tap_key
    assert_equal :running, @voice.state
    @voice.handle(:toggle)
    assert_equal %i[record cancel], @ears.calls
    @ears.text = "new tab"
    run_job
    assert_empty @runner.calls
  end

  # A stop before `wrangle do` has started, while there is no process yet to end, is not lost.
  def test_a_stop_before_the_run_starts_is_kept
    queued_jobs
    @ears.text = "new tab"
    @runner.replies = [[NEW_TAB, 0], ["step 1 ok", 0]]
    tap_key
    tap_key
    run_job # heard
    run_job # previewed; the run is next
    assert_equal 1, @jobs.length
    @voice.handle(:stop)
    run_job
    assert_equal 1, @runner.calls.length, "only the preview ran"
  end

  def test_esc_while_listening_cancels_the_recording
    tap_key
    @voice.handle(:escape)
    assert_equal %i[record cancel], @ears.calls
    refute @keys.bound
    @timers.first.last.call
    @voice.drain
    assert_equal [:hide, false], @hud.last
  end

  def test_a_forgotten_microphone_is_closed
    tap_key
    @timers.first.last.call
    @voice.drain
    assert_equal :idle, @voice.state
    assert_equal %i[record cancel], @ears.calls
  end

  def test_not_understood_says_the_agent_is_not_here_yet
    @ears.text = "Write me a poem about cats."
    @runner.replies = [["not understood: \"write me a poem\"; nothing was sent", 2]]
    tap_key
    tap_key
    style, title, detail = @hud.last
    assert_equal :failure, style
    assert_match(/not understood/, title)
    assert_match(/agent is not here yet/, detail)
    assert_equal 7, @timers.last.first
  end

  def test_nothing_heard_hides_and_nothing_runs
    @ears.text = ""
    tap_key
    tap_key
    assert_empty @runner.calls
    assert_equal [:hide, false], @hud.last
  end

  def test_another_window_in_front_stops_the_run
    @ears.text = "new tab"
    # The window changes while the request is previewed.
    @runner.replies = [-> { (@front = FRONT.merge("address" => "0x2")) && [NEW_TAB, 0] }]
    tap_key
    tap_key
    assert_equal 1, @runner.calls.length
    assert_equal [:failure, "Ghostty is no longer in front; nothing was sent", "", ""], @hud.last
  end

  # The request was for the window in front at the tap that sent it.
  def test_another_window_in_front_while_it_transcribes_stops_it
    queued_jobs
    @ears.text = "close the window"
    tap_key
    tap_key
    @front = FRONT.merge("address" => "0x2", "class" => "chromium")
    run_job
    assert_empty @runner.calls, "not even previewed for the other window"
    assert_equal [:failure, "Ghostty is no longer in front; nothing was sent", "", ""], @hud.last
  end

  def test_closing_a_terminal_asks_and_closing_another_app_does_not
    close = '[{"action":"close"}]'
    @ears.text = "Close the window."
    @runner.replies = [[close, 0]]
    tap_key
    tap_key
    assert_equal :confirming, @voice.state
    @voice.handle(:escape)

    @front = FRONT.merge("class" => "chromium")
    @runner.replies = [[close, 0], ["step 1 close the window ok", 0]]
    tap_key
    tap_key
    assert_equal :idle, @voice.state
    assert_equal [:done, "Close the window", "", ""], @hud.last
  end

  def test_a_desktop_that_does_not_answer_drops_the_recording
    tap_key
    broken = -> { raise Wrangle::DriverUnavailable, "hyprctl does not answer" }
    @voice.instance_variable_get(:@desktop).define_singleton_method(:front, &broken)
    @ears.define_singleton_method(:cancel) { (@calls << :cancel) && raise(Wrangle::DriverUnavailable, "gone") }
    tap_key
    assert_equal %i[record cancel], @ears.calls
    assert_equal [:failure, "hyprctl does not answer", "", ""], @hud.last
    assert_equal :idle, @voice.state
  end

  def test_a_tap_while_it_works_stops_it_and_its_result_is_dropped
    @ears.text = "new tab"
    @runner.replies = [[NEW_TAB, 0], ["step 1 ok", 0]]
    tap_key
    @voice.handle(:toggle)
    @voice.handle(:toggle) # before the transcript came back
    @voice.drain
    assert_equal :idle, @voice.state
    assert_empty @runner.calls, "the transcript of a stopped session is dropped"
    assert_equal [:hide, false], @hud.last
  end

  def test_dry_run_and_heard_text
    @voice = voice(settings: { dry: true, heard: "Opengithub.com" })
    @runner.replies = [['[{"action":"open","url":"github.com"}]', 0]]
    tap_key
    tap_key
    assert_empty @ears.calls
    assert_equal [["Open github.com", "--front", "--dry-run"], nil], @runner.calls.first
    assert_equal [:done, "Dry run, would:", "Open github.com", ""], @hud.last
  end

  def test_failures_show_what_the_tool_said
    @ears.text = "new tab"
    @runner.replies = [[NEW_TAB, 0], ["step 1 STOPPED: chromium is in front now", 1]]
    tap_key
    tap_key
    assert_equal [:failure, "step 1 STOPPED: chromium is in front now", "", ""], @hud.last
  end

  SUPER = '[{"action":"key","key":"super+2"}]'

  def test_a_super_chord_goes_out_from_an_empty_workspace_after_a_yes
    @front = nil
    @ears.text = "Press super 2."
    @runner.replies = [[SUPER, 0], ["step 1 key \"super+2\" ok", 0]]
    tap_key
    tap_key
    assert_equal :confirming, @voice.state
    assert_equal [:ask, "Press Super-2", "In the empty workspace"], @hud.last.first(3)

    @now += 3
    tap_key
    assert_equal [["Press super 2", "--front", "--window", "none"], SUPER], @runner.calls.last
    assert_equal [:done, "Press Super-2", "", ""], @hud.last
  end

  def test_anything_else_is_refused_on_an_empty_workspace
    @front = nil
    @ears.text = "whatever"
    [NEW_TAB, DELETE, '[{"action":"type","text":"x"}]', '[{"action":"key","key":"Return"}]', '[{"action":"close"}]',
     '[{"action":"key","key":"super+2"},{"action":"type","text":"x"}]'].each do |batch|
      @runner.replies = [[batch, 0]]
      calls = @runner.calls.length
      tap_key
      tap_key
      assert_equal :idle, @voice.state, batch
      assert_equal calls + 1, @runner.calls.length, "only previewed"
      assert_equal [:failure, "No window is in front; only Super shortcuts work here.", "", ""], @hud.last
    end
  end

  def test_a_window_that_comes_up_on_an_empty_workspace_stops_it
    @front = nil
    @ears.text = "press super 2"
    @runner.replies = [[SUPER, 0]]
    tap_key
    tap_key
    @front = FRONT
    @now += 3
    tap_key
    assert_equal 1, @runner.calls.length
    assert_equal [:failure, "A window came to the front; nothing was sent", "", ""], @hud.last
  end

  def test_a_broken_microphone_is_reported
    @ears.define_singleton_method(:record) { raise Wrangle::DriverUnavailable, "voxtype record start failed" }
    tap_key
    assert_equal [:failure, "voxtype record start failed", "", ""], @hud.last
    assert_equal :idle, @voice.state
  end
end
