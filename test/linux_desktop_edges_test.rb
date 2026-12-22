# frozen_string_literal: true

require "test_helper"
require "socket"
require_relative "here_command_test"

# The edges of the Linux desktop pieces: Hyprland when things go wrong, the app list, and the Wayland socket.
class LinuxDesktopEdgesTest < Minitest::Test
  Fake = HereCommandTest::FakeDesktop

  def setup
    super
    @fake = Fake.new
  end

  def desktop(run = @fake.method(:call), sleeper: ->(_) {})
    Wrangle::Hyprland.new(run:, pointer: @fake, keyboard: @fake, sleeper:)
  end

  def test_a_locked_screen_is_refused
    @fake.locked = true
    error = assert_raises(Wrangle::DriverUnavailable) { desktop.check! }
    assert_match(/locked/, error.message)
  end

  def test_with_nothing_in_front_nothing_is_sent
    @fake.front = nil
    error = assert_raises(Wrangle::Hyprland::Moved) { desktop.key("ctrl+s") }
    assert_match(/nothing is in front/, error.message)
    assert_empty @fake.sent
  end

  def test_a_desktop_shortcut_takes_the_new_front_window
    hypr = desktop
    hypr.key("super+1")
    assert_equal "0xb", hypr.expected
    hypr.key("alt+Tab")
    assert_equal(2, @fake.sent.count { _1[0] == "tap" })
  end

  def test_focus_waits_for_the_window_and_gives_up_in_time
    def @fake.dispatch(_lua) = "ok"
    @fake.front = nil
    hypr = desktop(sleeper: ->(_) { @fake.front = "0xa" })
    hypr.focus(@fake.windows.first)
    assert_equal "0xa", hypr.expected
    error = assert_raises(Wrangle::DriverUnavailable) { hypr.wait_until("never", seconds: -1) { false } }
    assert_equal "never", error.message
  end

  def test_an_older_hyprland_gets_the_dispatch_in_words
    calls = []
    run = lambda do |*command, input: ""|
      calls << command
      next ["unknown request", true] if command[1] == "dispatch" && command[2].start_with?("hl.")
      next [@fake.dispatch(command[3]), true] if command[1] == "dispatch"

      @fake.call(*command, input:)
    end
    desktop(run).focus(@fake.windows.first)
    assert_includes calls, ["hyprctl", "dispatch", "focuswindow", "address:0xa"]
  end

  def test_hyprctl_that_fails_or_says_nonsense
    error = assert_raises(Wrangle::DriverUnavailable) { desktop(->(*, **) { ["", false] }).windows }
    assert_match(/needs a Hyprland desktop/, error.message)
    error = assert_raises(Wrangle::DriverUnavailable) { desktop(->(*, **) { ["oops", true] }).front }
    assert_match(/activewindow did not answer: oops/, error.message)
  end

  def test_a_tool_that_fails_says_why
    run = ->(*command, input: "") { command.first == "grim" ? ["no output\n", false] : @fake.call(*command, input:) }
    error = assert_raises(Wrangle::DriverUnavailable) { desktop(run).screenshot("/tmp/x.png") }
    assert_equal "grim failed: no output", error.message
  end

  def test_a_jpeg_screenshot
    desktop.screenshot("/tmp/x.JPG")
    assert_equal ["grim", "-t", "jpeg", "-q", "85", "-o", "V-1", "/tmp/x.JPG"], @fake.sent.last
  end

  def test_look_without_a_front_window
    @fake.front = nil
    assert_nil desktop.look
  end

  def test_pictures_of_different_lengths_or_none_are_not_the_same
    refute Wrangle::Hyprland.same?(nil, [1])
    refute Wrangle::Hyprland.same?([1, 2], [1])
    assert Wrangle::Hyprland.same?([1, 2], [1, 2])
  end

  def test_a_click_outside_the_screen_is_refused
    assert_raises(ArgumentError) { desktop.click(4000, 10) }
    assert_raises(ArgumentError) { desktop.scroll(1, over: [10, -1]) }
  end

  def test_a_scroll_over_a_point
    desktop.scroll(-2, over: [200, 400])
    assert_includes @fake.sent, ["move", 100, 200, 1920, 1080]
    assert_equal(2, @fake.sent.count { _1 == ["scroll", -1, false] })
  end

  def test_a_scroll_back_with_nothing_in_front_afterwards_focuses_again
    @fake.follow = { [5, 5] => nil }
    desktop.scroll(1, back: true)
    assert_equal "0xb", @fake.front
  end

  def test_the_default_browser_when_xdg_settings_is_missing_or_silent
    @fake.browser = ""
    assert_nil desktop.default_browser
    missing = ->(*, **) { raise Wrangle::DriverUnavailable, "xdg-settings is not installed" }
    assert_nil desktop(missing).default_browser
  end

  def test_a_program_that_is_not_installed
    error = assert_raises(Wrangle::DriverUnavailable) { Wrangle::Hyprland::RUN.call("wrangle-no-such-tool-here") }
    assert_equal "wrangle-no-such-tool-here is not installed", error.message
    assert_equal ["hi", true], Wrangle::Hyprland::RUN.call("cat", input: "hi")
  end

  # HereCommand

  def here(run = @fake.method(:call))
    @out = StringIO.new
    @err = StringIO.new
    Wrangle::HereCommand.new(desktop: desktop(run), entries: Wrangle::DesktopEntries.new([]), launch: ->(*) {},
                             sleeper: ->(_) {}, out: @out, err: @err, input: StringIO.new)
  end

  def test_help_with_and_without_asking
    assert_equal 2, here.run([])
    assert_match(/wrangle here/, @out.string)
    assert_equal 0, here.run(%w[key --help])
    assert_equal 0, here.run(%w[help])
  end

  def test_unknown_commands_and_wrong_arguments_are_usage_errors
    command = here
    assert_equal 2, command.run(%w[wave])
    assert_match(/unknown: wrangle here wave/, @err.string)
    assert_equal 2, command.run(%w[scroll 1 2])
    assert_match(/scroll takes 1 or 3 argument/, @err.string)
    assert_equal 2, command.run(%w[click 1 x])
  end

  def test_a_scroll_over_a_point_of_the_picture
    assert_equal 0, here.run(%w[scroll -3 200 400 --sideways])
    assert_includes @fake.sent, ["move", 100, 200, 1920, 1080]
    assert_equal(3, @fake.sent.count { _1 == ["scroll", -1, true] })
  end

  def test_windows_with_nothing_in_front_marks_none
    @fake.front = nil
    assert_equal 0, here.run(%w[windows])
    refute_match(/^\*/, @out.string)
  end

  def test_a_missing_tool_is_unavailable_and_a_stolen_keyboard_stops
    assert_equal 5, here(->(*, **) { ["", false] }).run(%w[key a])
    assert_match(/Hyprland/, @err.string)
    @fake.front = "0xa"
    command = here
    @fake.steal_after = 1
    @fake.thief = "0xb"
    assert_equal 1, command.run(%w[type aaaaaaaaaaaaaaaaaaaaaaaa])
  end

  def test_leftover_words_in_a_plain_request_are_refused
    steps = Wrangle::Instant.new(here: true, linux: true).steps("new tab")
    assert_equal 2, here.steps(steps, %w[--front extra])
    assert_match(/unexpected: extra; nothing was sent/, @err.string)
  end

  def test_a_failure_after_a_step_names_the_step
    run = ->(*command, input: "") { command.first == "grim" ? ["broken", false] : @fake.call(*command, input:) }
    steps = Wrangle::Instant.new(here: true, linux: true).steps("new tab")
    assert_equal 5, here(run).steps(steps, %w[--front --shot /tmp/x.png])
    assert_match(/^step 1: grim failed: broken/, @err.string)
  end

  def test_launching_a_program_that_is_not_installed
    error = assert_raises(Wrangle::DriverUnavailable) { Wrangle::HereCommand::LAUNCH.call("wrangle-no-such-tool") }
    assert_equal "wrangle-no-such-tool is not installed", error.message
  end

  # DesktopEntries

  def test_folders_follow_xdg_or_their_defaults
    assert_equal ["/h/applications", "/a/applications", "/b/applications"],
                 Wrangle::DesktopEntries.folders("XDG_DATA_HOME" => "/h", "XDG_DATA_DIRS" => "/a:/b")
    assert_equal [File.join(Dir.home, ".local/share/applications"), "/usr/local/share/applications",
                  "/usr/share/applications"], Wrangle::DesktopEntries.folders({})
  end

  def test_odd_lines_and_unreadable_files_are_skipped
    Dir.mktmpdir("apps") do |dir|
      File.write(File.join(dir, "odd.desktop"), "[Desktop Entry]\n# comment\nName = Odd\nStartupWMClass=odd\n")
      File.symlink(File.join(dir, "gone"), File.join(dir, "broken.desktop"))
      entry = Wrangle::DesktopEntries.new([dir]).find("odd")
      assert_equal %w[odd Odd odd], entry.to_a
      assert_nil Wrangle::DesktopEntries.new([dir]).find("broken")
    end
  end

  # WaylandConnection

  def test_the_socket_path
    error = assert_raises(Wrangle::DriverUnavailable) { Wrangle::WaylandConnection.socket_path({}) }
    assert_match(/WAYLAND_DISPLAY/, error.message)
    assert_equal "/x/wl", Wrangle::WaylandConnection.socket_path("WAYLAND_DISPLAY" => "/x/wl")
    assert_equal "/r/wayland-1",
                 Wrangle::WaylandConnection.socket_path("WAYLAND_DISPLAY" => "wayland-1", "XDG_RUNTIME_DIR" => "/r")
    assert_equal "/run/user/#{Process.uid}/w", Wrangle::WaylandConnection.socket_path("WAYLAND_DISPLAY" => "w")
  end

  def wl_message(object, opcode, body = "".b) = [object, ((8 + body.bytesize) << 16) | opcode].pack("LL") + body

  # A compositor that answers every message with the given bytes, once.
  def with_peer(*answers)
    mine, theirs = UNIXSocket.pair
    thread = Thread.new do
      answers.each do |answer|
        theirs.read(8).unpack("LL").then { |_, word| theirs.read((word >> 16) - 8) }
        theirs.write(answer) if answer
      end
    end
    yield mine
  ensure
    thread&.join(1)
    mine&.close
    theirs&.close
  end

  def test_a_desktop_that_does_not_answer_times_out
    with_peer(nil, nil) do |socket|
      connection = Wrangle::WaylandConnection.new(socket, timeout: 0.05)
      assert_raises(Wrangle::DriverTimeout) { connection.finish }
    end
  end

  def test_other_events_are_skipped_and_a_missing_interface_is_refused
    other = wl_message(9, 3, [0].pack("L"))
    offer = wl_message(2, 1, [7].pack("L"))
    with_peer(nil, other + offer + wl_message(3, 0, [0].pack("L"))) do |socket|
      connection = Wrangle::WaylandConnection.new(socket)
      error = assert_raises(Wrangle::DriverUnavailable) { connection.send(:bind, "wl_seat") }
      assert_equal "this desktop offers no wl_seat", error.message
    end
  end

  def test_a_refusal_is_reported
    refusal = wl_message(1, 0, [1, 1, 8].pack("L3") + "invalid\0".b)
    with_peer(nil, refusal) do |socket|
      error = assert_raises(Wrangle::DriverUnavailable) { Wrangle::WaylandConnection.new(socket).finish }
      assert_equal "the desktop refused: invalid", error.message
    end
  end
end
