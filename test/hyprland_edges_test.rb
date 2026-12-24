# frozen_string_literal: true

require "test_helper"
require_relative "here_command_test"

# The Hyprland desktop at its edges: what it refuses, and the older ways it is asked. Nothing is sent anywhere.
class HyprlandEdgesTest < Minitest::Test
  def setup
    super
    @fake = HereCommandTest::FakeDesktop.new
  end

  def desktop(run: @fake.method(:call))
    Wrangle::Hyprland.new(run:, pointer: @fake, keyboard: @fake, sleeper: ->(_) {})
  end

  def test_a_missing_program_is_not_installed
    error = assert_raises(Wrangle::DriverUnavailable) { Wrangle::Hyprland::RUN.call("wrangle-no-such-program") }

    assert_equal "wrangle-no-such-program is not installed", error.message
  end

  def test_a_locked_screen_gets_nothing
    @fake.locked = true

    assert_raises(Wrangle::DriverUnavailable, "the screen is locked") { desktop.key("Return") }
    assert_empty @fake.sent
  end

  def test_with_nothing_in_front_nothing_is_sent
    @fake.front = nil
    error = assert_raises(Wrangle::Hyprland::Moved) { desktop.key("Return") }

    assert_equal "nothing is in front now", error.message
    assert_raises(Wrangle::DriverUnavailable) { desktop.picture_of_front("/tmp/x.ppm") }
    assert_nil desktop.look
  end

  # An empty workspace: hyprctl activewindow answers {}.
  def test_a_desktop_shortcut_needs_no_window_in_front
    @fake.front = nil
    @fake.steal_after = 1
    hypr = desktop
    hypr.key("super+2")

    assert_equal [["tap", ["super"], 3]], @fake.sent
    assert_equal "0xa", hypr.expected, "the window of the workspace it went to"
    hypr.key("ctrl+t")
    assert_equal ["tap", ["ctrl"], 20], @fake.sent.last
  end

  # Pinned to an empty workspace: a window that came up meanwhile does not get the chord, super+w say.
  def test_a_pin_to_no_window
    assert_raises(Wrangle::Hyprland::Moved) { desktop.pin("none") }
    @fake.front = nil
    hypr = desktop
    hypr.pin("none")
    @fake.front = "0xa"
    assert_raises(Wrangle::Hyprland::Moved) { hypr.key("super+w") }
    assert_empty @fake.sent

    @fake.front = nil
    hypr.key("super+2")
    assert_equal 1, @fake.sent.length
    assert_raises(Wrangle::Hyprland::Moved) { hypr.type("hi") }
  end

  def test_keys_for_an_app_are_refused_when_nothing_is_in_front
    @fake.front = nil
    %w[ctrl+t alt+Tab shift+a a Return].each do |combo|
      assert_raises(Wrangle::Hyprland::Moved, combo) { desktop.key(combo) }
    end
    hypr = desktop
    hypr.key("super+2") # to another empty workspace
    assert_raises(Wrangle::Hyprland::Moved) { hypr.type("hi") }
    assert_equal 1, @fake.sent.length
  end

  def test_a_desktop_shortcut_is_still_refused_when_locked_or_when_another_window_came_in_front
    hypr = desktop
    hypr.check!
    @fake.front = "0xa"
    assert_raises(Wrangle::Hyprland::Moved) { hypr.key("super+w") }
    @fake.front = nil
    @fake.locked = true
    assert_raises(Wrangle::DriverUnavailable) { hypr.key("super+2") }
    assert_empty @fake.sent
  end

  def test_a_desktop_shortcut_takes_whatever_comes_to_the_front
    hypr = desktop
    @fake.steal_after = 1
    hypr.key("super+1")

    assert_equal "0xa", hypr.expected
  end

  def test_an_older_hyprland_is_given_a_word_to_focus
    calls = []
    run = lambda do |*command, input: ""|
      calls << command
      next ["error: lua", true] if command[1] == "dispatch" && command[2].start_with?("hl.")
      next ["ok", true] if command[1] == "dispatch" && (@fake.front = command[3][/0x\w+/])

      @fake.call(*command, input:)
    end
    desktop(run:).focus(@fake.windows.first)

    assert_includes calls, %w[hyprctl dispatch focuswindow address:0xa]
  end

  def test_focus_waits_while_nothing_is_in_front
    asked = 0
    run = lambda do |*command, input: ""|
      next ["ok", true] if command[1] == "dispatch"

      asked += 1 if command[1] == "activewindow"
      @fake.front = asked > 1 ? "0xa" : nil
      @fake.call(*command, input:)
    end
    hypr = desktop(run:)
    hypr.focus(@fake.windows.first)

    assert_equal "0xa", hypr.expected
  end

  def test_a_window_that_never_comes_to_the_front_says_so
    hypr = desktop
    error = assert_raises(Wrangle::DriverUnavailable) { hypr.wait_until("never", seconds: -1) { false } }

    assert_equal "never", error.message
  end

  def test_hyprctl_that_does_not_answer_or_answers_nonsense
    error = assert_raises(Wrangle::DriverUnavailable) { desktop(run: ->(*, **) { ["", false] }).windows }
    assert_match(/needs a Hyprland desktop/, error.message)

    error = assert_raises(Wrangle::DriverUnavailable) { desktop(run: ->(*, **) { ["nope", true] }).windows }
    assert_match(/hyprctl clients did not answer: nope/, error.message)
  end

  def test_a_tool_that_fails_says_what_it_said
    run = ->(*command, input: "") { command.first == "grim" ? ["no output\n", false] : @fake.call(*command, input:) }
    error = assert_raises(Wrangle::DriverUnavailable) { desktop(run:).screenshot("/tmp/s.png") }

    assert_equal "grim failed: no output", error.message
  end

  def test_a_jpeg_screenshot_is_asked_for_as_jpeg
    desktop.screenshot("/tmp/s.JPG")

    assert_includes @fake.sent, %w[grim -t jpeg -q 85 -o V-1 /tmp/s.JPG]
  end

  def test_a_point_off_the_screen_is_refused
    assert_raises(ArgumentError) { desktop.click(4000, 10) }
    assert_raises(ArgumentError) { desktop.click(10, -1) }
  end

  def test_scrolling_over_a_point_goes_there
    desktop.scroll(2, over: [200, 400])

    assert_includes @fake.sent, ["move", 100, 200, 1920, 1080]
    assert_equal(2, @fake.sent.count { _1.first == "scroll" })
  end

  def test_scrolling_back_when_nothing_is_in_front_brings_the_window_back
    hypr = desktop
    def @fake.finish = (@front = nil)
    hypr.scroll(-1, back: true)

    assert_includes @fake.sent, ["scroll", -1, false]
    assert_equal "0xb", @fake.front
  end

  def test_details_of_other_sizes_are_never_the_same
    refute Wrangle::Hyprland.same_within?(nil, [1, 1, "abc"], [0, 0, 1, 1])
    refute Wrangle::Hyprland.same_within?([1, 1, "abc"], [2, 1, "abcabc"], [0, 0, 1, 1])
    refute Wrangle::Hyprland.same?([1, 2], [1])
  end

  def test_grim_without_a_ppm_is_refused
    assert_raises(Wrangle::DriverUnavailable) { Wrangle::Hyprland.ppm("PNG") }
    assert_equal [2, 1, "abcdef"], Wrangle::Hyprland.ppm("P6\n2 1\n255\nabcdef")
    ["", "abcde", "abcdefg"].each do |bytes|
      error = assert_raises(Wrangle::DriverUnavailable) { Wrangle::Hyprland.ppm("P6\n2 1\n255\n#{bytes}") }
      assert_match(/incomplete picture/, error.message)
    end
  end

  # Omarchy's own entry starts whichever browser is chosen there; no window has its name.
  def test_the_browser_behind_omarchys_entry
    said = { "xdg-settings" => "omarchy-browser.desktop\n", "omarchy-cmd-default-browser" => "chromium.desktop\n" }
    run = ->(*command, **) { [said.fetch(command.first), true] }
    assert_equal "chromium", desktop(run:).default_browser

    said["omarchy-cmd-default-browser"] = ""
    assert_nil desktop(run:).default_browser
  end

  def test_no_default_browser_when_xdg_settings_is_missing
    run = ->(*, **) { raise Wrangle::DriverUnavailable, "xdg-settings is not installed" }

    assert_nil desktop(run:).default_browser
  end

  def test_a_click_in_a_window_that_vanishes_under_the_pointer_says_nothing_was_clicked
    hypr = desktop
    window = hypr.picture_of_front(File.join(Dir.tmpdir, "w-#{Process.pid}.ppm"))
    detail = hypr.detail(window)
    look = hypr.look
    def @fake.finish = (@front = nil)
    error = assert_raises(Wrangle::Hyprland::Moved) do
      hypr.click_in(window, [500, 400], look:, detail:, box: [0, 0, 10, 10])
    end

    assert_match(/nothing came in front under the pointer/, error.message)
    refute(@fake.sent.any? { _1.first == "press" })
  end
end
