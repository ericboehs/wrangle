# frozen_string_literal: true

require "test_helper"

# `wrangle here` and `wrangle do` on a Linux desktop, with hyprctl, wtype, grim and the pointer replaced.
class HereCommandTest < Minitest::Test
  # Answers like a Hyprland desktop, and writes down what it was told to do.
  class FakeDesktop
    attr_reader :sent, :layout
    attr_accessor :windows, :front, :locked, :pointer, :steal_after, :thief, :follow, :transform, :close_after,
                  :back_to, :browser, :looks, :early_look, :details, :on_press, :layers, :alone,
                  :stays

    def initialize
      @sent = []
      @windows = [window("0xa", "chromium", 10, 1), window("0xb", "foot", 20, 0)]
      @front = "0xb"
      @locked = false
      @pointer = [5, 5]
      @thief = "0xa"
      @follow = {}
      @back_to = "0xa"
      @browser = "chromium.desktop\n"
    end

    def window(address, name, pid, order)
      { "address" => address, "class" => name, "initialClass" => name, "pid" => pid, "mapped" => true, "title" => "T",
        "focusHistoryID" => order, "at" => [100, 100], "size" => [800, 600],
        "workspace" => { "id" => 1, "name" => "1" }, "floating" => false, "fullscreen" => 0 }
    end

    def call(*command, input: "")
      case command.first
      when "hyprctl" then [hyprctl(*command.drop(1)), true]
      when "grim" then [grim(command), true]
      when "xdg-settings" then [browser, !browser.empty?]
      else
        @sent << (input.empty? ? command : [*command, input])
        steal
        ["", true]
      end
    end

    # A coarse look (the early one until the window's picture is taken), or its full pixels, to stdout or as the
    # window's picture.
    def grim(command)
      # The window's own picture, without what lies over it.
      return alone || ppm if command.include?("-T")

      if command.last == "-"
        return details&.shift || ppm if command.include?("-g") && !command.include?("-s")

        return (@pictured ? nil : early_look) || looks&.shift || "P6 picture"
      end

      @sent << command
      if command.include?("-g")
        @pictured = true
        File.binwrite(command.last, details&.shift || ppm)
      end
      ""
    end

    # The window's pixels, all black but one at x, y.
    def ppm(width = 1600, height = 1200, spot: nil)
      bytes = "\0".b * (width * height * 3)
      bytes.setbyte(((spot[1] * width) + spot[0]) * 3, 255) if spot
      "P6\n#{width} #{height}\n255\n".b + bytes
    end

    # Another window takes the keyboard; one that is not there yet is a new window of chromium.
    def steal
      close_dialog if close_after == @sent.length
      return unless steal_after == @sent.length

      @windows += [window(thief, "chromium", 10, 0)] unless @windows.any? { _1["address"] == thief }
      @front = thief
    end

    # Return closes the dialog, and the keyboard goes back.
    def close_dialog
      @windows = @windows.reject { _1["address"] == thief }
      @front = back_to
    end

    def hyprctl(what, argument)
      return dispatch(argument) if what == "dispatch"

      JSON.generate(
        case what
        when "clients" then @windows
        when "activewindow" then @windows.find { _1["address"] == @front } || {}
        when "locked" then { "locked" => @locked }
        when "cursorpos" then { "x" => @pointer[0], "y" => @pointer[1] }
        when "layers" then @layers || {}
        else [{ "name" => "V-1", "width" => 3840, "height" => 2160, "scale" => 2.0, "x" => 0, "y" => 0,
                "transform" => @transform, "focused" => true, "activeWorkspace" => { "id" => 1 },
                "specialWorkspace" => { "id" => 0 } }]
        end
      )
    end

    def dispatch(lua)
      if lua.include?("window.close")
        @sent << [lua]
        @windows = @windows.reject { lua.include?(_1["address"]) } unless stays
        return "ok"
      end

      @front = lua[/address:(0x\w+)/, 1]
      "ok"
    end

    # Stands in for WaylandPointer and WaylandKeyboard.
    def open(**layout)
      @layout = layout unless layout.empty?
      yield(self)
    end

    def tap(held, code)
      @sent << ["tap", held, code]
      steal
    end

    def finish = nil

    # With Hyprland's follow_mouse, the window under the pointer takes the keyboard.
    def move(x, y, *extent)
      @pointer = [x, y]
      @front = follow.fetch([x, y], @front)
      @sent << ["move", x, y, *extent]
    end

    def press(button)
      @sent << ["press", button]
      on_press&.call
    end

    def release(button) = @sent << ["release", button]
    def scroll(notches, horizontal:) = @sent << ["scroll", notches, horizontal]
  end

  # Stands in for ScreenText: answers each read with the next list of lines.
  class FakeReader
    attr_reader :sides
    attr_accessor :answers, :missing, :while_reading, :dead

    def initialize(*answers)
      @answers = answers
      @sides = []
    end

    def ensure! = missing && raise(Wrangle::DriverUnavailable, "clicking by name needs a text reader: pip install")
    # A python without rapidocr is there, but the reader does not start.
    def start! = ensure! || (dead && raise(Wrangle::DriverUnavailable, "the text reader failed: no rapidocr"))
    def close = nil

    def read(path)
      @sides << File.binread(path)[/\AP6\s+\d+\s+\d+/]
      while_reading&.call
      (@answers.shift || []).map { |text, x, y| { "text" => text, "x" => x, "y" => y, "w" => 80, "h" => 20 } }
    end
  end

  def setup
    super
    @reader = FakeReader.new
    @fake = FakeDesktop.new
    @out = StringIO.new
    @err = StringIO.new
    @launched = []
    @apps = Dir.mktmpdir("apps")
    File.write(File.join(@apps, "chromium.desktop"),
               "[Desktop Entry]\nName=Chromium\nExec=chromium\n[Desktop Action x]\nName=New\n")
    File.write(File.join(@apps, "org.gnome.Calculator.desktop"), "[Desktop Entry]\nName=Calculator\n")
    File.write(File.join(@apps, "hidden.desktop"), "[Desktop Entry]\nName=Hidden\nNoDisplay=true\n")
  end

  def teardown
    FileUtils.remove_entry(@apps)
    super
  end

  def command
    desktop = Wrangle::Hyprland.new(run: @fake.method(:call), pointer: @fake, keyboard: @fake, sleeper: ->(_) {})
    if @impatient
      desktop.define_singleton_method(:wait_until) do |problem, **, &look|
        300.times { (found = look.call) && (return found) }
        raise Wrangle::DriverUnavailable, problem
      end
    end
    launch = lambda do |*words|
      @launched << words
      @fake.windows += @new_windows || [@fake.window("0xc", "new", 30, 0)] if words.first == "gtk-launch"
      @fake.windows.each { _1["title"] = "Example" } if words.first == "xdg-open" && !@on_open
      @on_open&.call
      @opener if words.first == "xdg-open"
    end
    Wrangle::HereCommand.new(desktop:, entries: Wrangle::DesktopEntries.new([@apps]), launch:, sleeper: ->(_) {},
                             out: @out, err: @err, input: StringIO.new("from stdin"), reader: @reader)
  end

  def ask(request, *argv) = command.steps(Wrangle::Instant.new(here: true, linux: true).steps(request), argv)

  def test_shortcuts_are_the_linux_ones_and_go_to_the_named_app
    assert_equal 0, ask("new tab then type hi", "--app", "Chromium")
    assert_equal "0xa", @fake.front
    assert_equal [["tap", ["ctrl"], 20], ["wtype", "-", "hi"]], @fake.sent
    assert_nil @fake.layout, "the keycodes are US places, so the keymap is always the US one"
    assert_equal "step 1 key \"ctrl+t\" ok\nstep 2 type 2 characters ok\n", @out.string
  end

  def test_an_app_that_is_not_running_is_started
    assert_equal 0, ask("open calculator then type 1", "--here")
    assert_equal [["gtk-launch", "org.gnome.Calculator"]], @launched
    assert_equal "0xc", @fake.front
  end

  def test_what_cannot_be_done_is_refused_before_anything_is_sent
    { ["new tab"] => /--app NAME, or --front/, ["new tab", "--app", "Hidden"] => /no app named "Hidden"/,
      ["new tab", "--app", "x", "--front"] => /not both/ }
      .each do |(request, *argv), reason|
        assert_equal 2, ask(request, *argv)
        assert_match reason, @err.string
      end
    @fake.locked = true

    assert_equal 5, ask("new tab", "--front")
    assert_match(/locked; nothing was sent/, @err.string)
    assert_empty @fake.sent
  end

  def test_it_stops_when_another_window_takes_the_keyboard
    @fake.steal_after = 1

    assert_equal 1, ask("type #{"long text " * 5}then press enter", "--front")
    assert_equal 1, @fake.sent.length
    assert_match(/step 1 STOPPED: chromium is in front now/, @out.string)
  end

  # Wrangle Voice confirmed the request for one window; a run that starts with another one in front sends nothing.
  def test_a_run_pinned_to_a_window_sends_nothing_when_another_is_in_front
    assert_equal 1, ask("new tab", "--front", "--window", "0xa")
    assert_empty @fake.sent
    assert_equal "STOPPED: foot is in front now, not the window it was for; nothing was sent\n", @out.string

    assert_equal 0, ask("new tab", "--front", "--window", "0xb")
    assert_equal [["tap", ["ctrl"], 20]], @fake.sent
    assert_equal 2, ask("new tab", "--window", "0xb")
  end

  def test_another_window_of_the_same_app_that_was_there_is_refused
    @fake.windows += [@fake.window("0xd", "chromium", 10, 2)]
    @fake.thief = "0xd"
    @fake.steal_after = 1

    assert_equal 1, ask("new tab then close tab", "--app", "chromium")
    assert_equal 1, @fake.sent.length
  end

  def test_a_dialog_the_app_opens_itself_gets_the_typing
    @fake.thief = "0xe"
    @fake.steal_after = 1

    assert_equal 0, ask("press ctrl+s then type name", "--app", "chromium"), @out.string
    assert_equal "0xe", @fake.front
    assert_equal %w[wtype - name], @fake.sent.last
  end

  def test_a_dialog_listed_before_it_takes_the_keys_still_gets_them
    desktop = Wrangle::Hyprland.new(run: @fake.method(:call), sleeper: ->(_) {})
    desktop.check!
    @fake.windows += [@fake.window("0xe", "foot", 20, 0)]
    desktop.check! # the dialog is mapped, the keys are still with its parent
    @fake.front = "0xe"
    desktop.check!

    assert_equal "0xe", desktop.expected
  end

  def test_after_the_dialog_closes_its_window_gets_the_next_key
    @fake.thief = "0xe"
    @fake.steal_after = 1
    @fake.close_after = 2

    assert_equal 0, ask("press ctrl+s then press enter then close tab", "--app", "chromium"), @out.string
    assert_equal ["tap", ["ctrl"], 17], @fake.sent.last
  end

  def test_after_the_dialog_another_window_that_was_there_is_still_refused
    @fake.windows += [@fake.window("0xd", "chromium", 10, 2)]
    @fake.thief = "0xe"
    @fake.steal_after = 1
    @fake.close_after = 2
    @fake.back_to = "0xd"

    assert_equal 1, ask("press ctrl+s then press enter then close tab", "--app", "chromium")
    assert_equal 2, @fake.sent.length
  end

  def test_the_window_behind_an_open_dialog_is_refused
    @fake.thief = "0xe"
    @fake.steal_after = 1
    @fake.close_after = 2
    @fake.define_singleton_method(:close_dialog) { @front = back_to } # the dialog stays

    assert_equal 1, ask("press ctrl+s then press enter then close tab", "--app", "chromium")
    assert_equal 2, @fake.sent.length
  end

  def test_without_a_default_browser_the_front_window_that_changes_is_taken
    @fake.browser = ""
    @fake.windows << @fake.window("0xf", "", 40, 3)
    @on_open = -> { @fake.front = "0xa" }

    assert_equal 0, ask("open example.com", "--here"), @err.string
    assert_equal "0xa", @fake.front
    refute command.send(:belongs?, @fake.windows.last, "", nil), "an empty class is no app"
  end

  # How xdg-open ended, or that it still runs (nil), as Process.detach tells it.
  def opener(code)
    status = Struct.new(:exitstatus) { def success? = exitstatus.zero? }.new(code)
    @opener = Struct.new(:value) { def alive? = value.exitstatus.nil? }.new(status)
  end

  # The page that is open already, opened again: a new tab with the same title in the same window.
  def test_an_address_that_changes_no_title_is_opened_when_xdg_open_says_so
    opener(0)
    @on_open = -> {}
    @fake.windows += [@fake.window("0xd", "chromium", 10, 2)]

    assert_equal 0, ask("open 127.0.0.1:8123 then type hi", "--here"), @err.string
    assert_equal [%w[xdg-open http://127.0.0.1:8123]], @launched
    assert_equal "step 1 open http://127.0.0.1:8123 ok, handed to chromium; no window or title changed\n" \
                 "step 2 type 2 characters ok\n", @out.string
    assert_equal "0xa", @fake.front, "the browser window used last"
  end

  def test_an_address_xdg_open_could_not_open_is_reported
    opener(4)
    @on_open = -> { @fake.windows.first["title"] = "a title that changes by itself" }

    assert_equal 5, ask("open 127.0.0.1:8123 then type hi", "--here")
    assert_match(%r{xdg-open could not open http://127\.0\.0\.1:8123 \(exit code 4\)}, @err.string)
    assert_empty @out.string
    assert_empty @fake.sent

    @fake.browser = ""
    assert_equal 5, ask("open example.com", "--here")
  end

  def test_an_address_nobody_shows_is_a_failure
    @on_open = -> {}
    @fake.windows.shift
    [0, nil].each do |code|
      opener(code)
      assert_equal 5, impatient { ask("open example.com", "--here") }, "no browser window, whatever xdg-open says"
      assert_match(/no window of chromium came up for https:/, @err.string)
    end
    @fake.windows.unshift(@fake.window("0xa", "chromium", 10, 1))
    assert_equal 5, impatient { ask("open example.com", "--here") }, "xdg-open still runs and nothing changed"
  end

  # Gives up after a few hundred looks, not 15 seconds.
  def impatient
    @impatient = true
    yield
  ensure
    @impatient = false
  end

  def test_an_unknown_browser_that_took_the_address_is_reported_but_gets_no_keys
    opener(0)
    @fake.browser = ""
    @on_open = -> {}

    assert_equal 1, ask("open example.com then type hi", "--here")
    assert_match(/\Astep 1 open \S+ ok, handed to the default browser; no other window came to the front$/, @out.string)
    assert_match(/step 2 STOPPED: cannot tell which window the address opened in/, @out.string)
    assert_empty @fake.sent
  end

  def test_of_changed_browser_windows_the_last_used_is_taken
    @fake.windows += [@fake.window("0xd", "chromium", 10, 2)]
    @fake.windows.first["focusHistoryID"] = 3

    assert_equal 0, ask("open example.com then type hi", "--here"), @err.string
    assert_equal "0xd", @fake.front
  end

  def test_a_started_app_takes_its_own_window_not_another_new_one
    @new_windows = [@fake.window("0xf", "other", 50, 0), @fake.window("0xc", "org.gnome.Calculator", 30, 0)]

    assert_equal 0, ask("open calculator then type 1", "--here")
    assert_equal "0xc", @fake.front
  end

  def test_scrolling_in_a_request_leaves_the_pointer_so_keys_stay_with_the_window
    @fake.windows += [@fake.window("0xd", "chromium", 10, 2)]
    @fake.follow = { [5, 5] => "0xd" }

    assert_equal 0, ask("scroll down then close tab", "--app", "chromium"), @out.string
    assert_equal "0xa", @fake.front
    assert_equal ["tap", ["ctrl"], 17], @fake.sent.last
    assert_equal(1, @fake.sent.count { _1.first == "move" })
  end

  def test_an_address_is_taken_only_by_the_default_browser
    @fake.windows.reverse!

    assert_equal 0, ask("open example.com then type hi", "--here"), @err.string
    assert_equal [%w[xdg-open https://example.com]], @launched
    assert_equal "0xa", @fake.front
  end

  def test_a_rotated_monitor_is_as_tall_as_its_picture
    @fake.transform = 1

    assert_equal 0, command.run(%w[click 2000 3000]), @err.string
    assert_equal ["move", 1000, 1500, 1080, 1920], @fake.sent.first
  end

  def test_negative_numbers_anywhere_after_scroll_or_type
    assert_equal 0, command.run(%w[--sideways scroll -3]), @err.string
    assert_equal 0, command.run(%w[type -5]), @err.string
    assert_equal [["scroll", -1, true]] * 3, @fake.sent[1, 3]
    assert_equal %w[wtype - -5], @fake.sent.last
  end

  def test_a_click_waits_for_the_pointer_to_be_there_and_counts_in_picture_pixels
    assert_equal 0, command.run(%w[click 300 200 --count 2])
    assert_equal ["move", 150, 100, 1920, 1080], @fake.sent.first
    assert_equal 2, @fake.sent.count(%w[press left])

    def @fake.move(*) = nil
    assert_equal 5, command.run(%w[click 900 900])
    assert_match(/nothing was pressed/, @err.string)
  end

  def test_scrolling_up_over_the_front_window_puts_the_pointer_back
    assert_equal 0, command.run(%w[scroll -2]), @err.string
    assert_equal ["move", 500, 400, 1920, 1080], @fake.sent.first
    assert_equal [["scroll", -1, false]] * 2, @fake.sent[1, 2]
    assert_equal ["move", 5, 5, 1920, 1080], @fake.sent.last
  end

  def test_the_window_under_the_pointer_put_back_does_not_keep_the_keyboard
    @fake.follow = { [5, 5] => "0xa" }

    assert_equal 0, command.run(%w[scroll 2]), @err.string
    assert_equal "0xb", @fake.front
  end

  def test_a_scroll_by_an_amount_turns_that_many_notches
    { "scroll down" => 8, "scroll up a little" => -2, "scroll down half a page" => 6, "scroll down a lot" => 24,
      "scroll to the top" => -120, "scroll to bottom" => 120 }.each do |request, notches|
      @fake.sent.clear
      assert_equal 0, ask(request, "--front"), @err.string
      assert_equal [["scroll", notches <=> 0, false]] * notches.abs, @fake.sent.select { _1.first == "scroll" }, request
    end
  end

  def test_a_scroll_that_moves_nothing_says_so
    assert_equal 0, ask("scroll down", "--front")
    assert_equal "step 1 scroll down ok, but nothing moved\n", @out.string
  end

  def test_keys_text_pictures_and_windows
    here = command

    assert_equal 0, here.run(%w[key ctrl+plus])
    assert_equal 0, here.run(%w[type -])
    assert_equal 0, here.run(%W[type a\tb\n])
    assert_equal 0, here.run(%w[screenshot /tmp/x.jpg])
    assert_equal 0, here.run(%w[windows])
    assert_equal ["tap", %w[ctrl shift], 13], @fake.sent.first
    assert_equal [%w[wtype - a], ["tap", [], 15], %w[wtype - b], ["tap", [], 28]], @fake.sent[2, 4]
    assert_includes @fake.sent.last, "V-1"
    assert_match(/^\* 20 +foot/, @out.string)
    assert_equal 2, here.run(%w[key hyper+x])
    assert_equal 2, here.run(%w[click 1])
  end

  def presses = @fake.sent.select { _1.first == "press" }

  def test_a_name_is_clicked_in_its_middle_on_a_picture_of_the_front_window_alone
    @reader.answers = [[["Cancel", 0, 0], ["Save", 200, 100]]]

    assert_equal 0, ask("click Save", "--front"), @err.string
    assert_equal ["grim", "-t", "ppm", "-g", "100,100 800x600"], @fake.sent.first[0..-2]
    assert_equal(["move", 220, 155, 1920, 1080], @fake.sent.find { _1.first == "move" })
    assert_equal [%w[press left]], presses
    assert_equal ["P6\n1600 1200"], @reader.sides, "one read of the very picture the click is checked against"
    assert_equal "step 1 click \"Save\" ok at 440,310\n", @out.string, "pixels of the screenshot, as click X Y takes"
  end

  def test_a_pointer_over_the_window_goes_to_its_corner_before_every_picture
    @reader.answers = [[["Save", 0, 0]]] * 2
    @fake.pointer = [300, 300]

    assert_equal 0, ask("click Save then click Save", "--front"), @out.string
    moves = @fake.sent.select { _1.first == "move" }.map { _1[1, 2] }
    assert_equal [[100, 100], [120, 105], [100, 100], [120, 105]], moves, "the lit button is left before each read"
    assert_equal "0xb", @fake.front
  end

  def test_a_pointer_away_from_the_window_is_left_alone
    @reader.answers = [[["Save", 0, 0]]]

    assert_equal 0, command.run(%w[click-text Save]), @err.string
    assert_equal([[120, 105]], @fake.sent.select { _1.first == "move" }.map { _1[1, 2] })
  end

  def test_double_and_right_clicks_by_name
    @reader.answers = [[["Save", 0, 0]]] * 4

    assert_equal 0, ask("double click Save then right click Save", "--front"), @err.string
    assert_equal [%w[press left], %w[press left], %w[press right]], presses
    assert_match(/step 1 double click "Save" ok.*\nstep 2 right click "Save" ok/, @out.string)
  end

  def test_a_name_that_is_there_twice_or_not_at_all_stops_the_batch
    @reader.answers = [[["Twin", 0, 0], ["Twin", 0, 300]]]

    assert_equal 1, ask("click Twin then type hi", "--front")
    assert_match(/step 1 STOPPED: "Twin" is there 2 times \("Twin" at 240,210, "Twin" at 240,510, in pixels of the s/,
                 @out.string)

    @reader.answers = [[["Cancel", 0, 0]]]
    assert_equal 1, ask("click Save then type hi", "--front")
    assert_match(/STOPPED: no "Save" in the front window \(foot\); nothing was clicked; it reads "Cancel"/, @out.string)
    @reader.answers = [[]]
    assert_equal 1, command.run(%w[click-text Save])
    assert_match(/no "Save" in the front window \(foot\); nothing was clicked$/, @err.string)
    assert_empty presses
    refute(@fake.sent.any? { _1.first == "wtype" })
  end

  def test_without_a_text_reader_the_whole_request_is_refused_before_anything_is_sent
    @reader.missing = true

    assert_equal 5, ask("new tab then click Save", "--front")
    assert_match(/needs a text reader: pip install; nothing was sent/, @err.string)
    assert_empty @fake.sent
  end

  def test_nothing_is_clicked_when_the_window_moved_or_changed_after_its_picture
    @reader.answers = [[["Save", 0, 0]]] * 4
    @reader.while_reading = -> { @fake.windows.last["at"] = [110, 100] }

    assert_equal 1, command.run(%w[click-text Save])
    assert_match(/moved or changed after its picture was taken; nothing was clicked/, @err.string)

    @reader.while_reading = nil
    @fake.looks = ["P6 picture", "P6 picture", "P6 #{"\xFF" * 400}".b]
    @err.truncate(0)
    assert_equal 1, command.run(%w[click-text Save])
    assert_match(/moved or changed after its picture was taken/, @err.string)
    assert_empty presses
  end

  def test_nothing_is_clicked_when_the_window_was_still_changing_while_its_picture_was_taken
    @reader.answers = [[["Save", 0, 0]]] * 2
    @fake.early_look = "P6 #{"\xFF" * 400}".b

    assert_equal 1, command.run(%w[click-text Save])
    assert_match(/still changing while its picture was taken; nothing was clicked/, @err.string)
    assert_empty presses
  end

  def test_nothing_is_clicked_when_the_pixels_around_the_name_changed
    @reader.answers = [[["Save", 200, 100]]] * 3
    @fake.details = [@fake.ppm, @fake.ppm(spot: [240, 110]), @fake.ppm(spot: [240, 110])]

    assert_equal 1, command.run(%w[click-text Save])
    assert_match(/moved or changed after its picture was taken/, @err.string)
    assert_empty presses

    @fake.details = [@fake.ppm, @fake.ppm(spot: [240, 110]), @fake.ppm]
    assert_equal 0, command.run(%w[click-text Save]), "a text cursor that blinked off again a moment later"

    @fake.details = [@fake.ppm, @fake.ppm(spot: [900, 900])]
    assert_equal 0, command.run(%w[click-text Save]), "a change elsewhere is a blinking cursor, not this name"
  end

  def test_nothing_is_clicked_under_a_floating_or_pinned_window
    @reader.answers = [[["Save", 0, 0]]] * 6
    @fake.windows += [@fake.window("0xd", "pavucontrol", 40, 2).merge("floating" => true, "at" => [130, 90])]

    assert_equal 1, ask("click Save then type hi", "--front")
    assert_match(/STOPPED: pavucontrol lies over foot; nothing was clicked/, @out.string)
    assert_empty presses

    @fake.windows.last.merge!("workspace" => { "id" => 2 })
    assert_equal 0, command.run(%w[click-text Save]), "on a workspace that does not show, it covers nothing"
    @fake.windows.last.merge!("pinned" => true)
    assert_equal 1, command.run(%w[click-text Save]), "a pinned one shows everywhere"
  end

  def test_a_floating_window_away_from_the_name_or_under_the_front_one_covers_nothing
    @reader.answers = [[["Save", 0, 0]]] * 3
    @fake.windows += [@fake.window("0xd", "pavucontrol", 40, 2).merge("floating" => true, "at" => [600, 500])]

    assert_equal 0, command.run(%w[click-text Save]), "only the name's box counts, not the whole window"
    @fake.windows.last["at"] = [130, 90]
    @fake.windows[1]["floating"] = true
    assert_equal 0, command.run(%w[click-text Save]), "the floating front window is raised over the other"
    @fake.windows[1].merge!("floating" => false, "fullscreen" => 2)
    assert_equal 0, command.run(%w[click-text Save]), "a fullscreen window hides the floating ones"
    assert_equal 3, presses.length
  end

  def test_nothing_is_clicked_under_a_notification_or_launcher
    @reader.answers = [[["Save", 0, 0]]] * 4
    note = { "namespace" => "notifications", "x" => 110, "y" => 95, "w" => 300, "h" => 40 }
    @fake.layers = { "V-1" => { "levels" => { "0" => [], "2" => [note] } } }

    assert_equal 1, command.run(%w[click-text Save])
    assert_match(/notifications lies over foot; nothing was clicked/, @err.string)
    @fake.windows[1]["fullscreen"] = 1
    assert_equal 1, command.run(%w[click-text Save]), "a maximised window leaves the top layer showing"
    @fake.windows[1]["fullscreen"] = 2
    assert_equal 0, command.run(%w[click-text Save]), "a top layer is hidden by a fullscreen window"
    @fake.layers["V-1"]["levels"]["3"] = [note]
    assert_equal 1, command.run(%w[click-text Save]), "an overlay one is not"
    assert_equal 1, presses.length
  end

  # Omarchy's dock and notification layers: far larger than what they show, and clicks go through the rest.
  def omarchy(name, box, level: "2")
    layer = %w[x y w h].zip(box).to_h.merge("namespace" => name)
    @fake.layers = { "V-1" => { "levels" => { level => [layer] } } }
  end

  # The notification layer, all of it over foot.
  TOASTS = [150, 60, 750, 640].freeze

  def test_an_omarchy_layer_that_shows_nothing_near_the_name_is_no_obstacle
    @reader.answers = [[["Save", 200, 100]]] * 4
    omarchy("omarchy-dock", [0, 26, 1920, 1054])
    assert_equal 0, command.run(%w[click-text Save])

    omarchy("omarchy-notifications", TOASTS, level: "3")
    @fake.alone = @fake.ppm(spot: [500, 100])
    assert_equal 1, command.run(%w[click-text Save]), "chromium shows under the toasts too: their box is unknown"
    @fake.windows[0]["workspace"] = { "id" => 2 }
    assert_equal 0, command.run(%w[click-text Save]), "a toast more than 48 away"
    @fake.alone = @fake.ppm.sub("\0".b, "\x08".b)
    assert_equal 0, command.run(%w[click-text Save]), "a window drawn slightly see-through"
    assert_equal 3, presses.length
  end

  def test_nothing_is_clicked_where_an_omarchy_layer_shows_something
    @reader.answers = [[["Save", 200, 100]]] * 4
    omarchy("omarchy-notifications", TOASTS, level: "3")
    [[240, 110], [370, 110], [240, 30]].each do |spot|
      @fake.alone = @fake.ppm(spot:)
      assert_equal 1, command.run(%w[click-text Save]), "drawn at #{spot}: over the name, or so near it takes clicks"
    end
    assert_match(/omarchy-notifications lies over foot; nothing was clicked/, @err.string)
    @fake.alone = "no such window"
    assert_equal 5, command.run(%w[click-text Save]), "no picture proves nothing"
    assert_empty presses
  end

  def test_a_grim_that_cannot_picture_one_window_proves_nothing
    @reader.answers = [[["Save", 200, 100]]]
    omarchy("omarchy-dock", [0, 26, 1920, 1054])
    old = @fake.method(:grim)
    @fake.define_singleton_method(:call) do |*command, input: ""|
      command.include?("-T") ? ["unknown option -T", false] : super(*command, input:)
    end

    assert old
    assert_equal 1, command.run(%w[click-text Save])
    assert_empty presses
  end

  def test_the_edge_that_brings_back_a_hidden_dock_is_never_clicked
    @reader.answers = [[["Save", 200, 100]]] * 4
    # The name is at 198,148 to 242,162 on the desktop, its margin included.
    { [0, 0, 1920, 170] => 0, [0, 135, 1920, 207] => 1, [190, 26, 207, 1054] => 1, [0, 26, 207, 1054] => 0 }
      .each { |box, code| omarchy("omarchy-dock", box) || assert_equal(code, command.run(%w[click-text Save]), box) }
  end

  def test_another_layer_beside_a_sparse_one_still_covers
    @reader.answers = [[["Save", 200, 100]]]
    omarchy("omarchy-dock", [0, 26, 1920, 1054])
    menu = { "namespace" => "omarchy-menu", "x" => 0, "y" => 0, "w" => 1920, "h" => 1080 }
    @fake.layers["V-1"]["levels"]["3"] = [menu]

    assert_equal 1, command.run(%w[click-text Save])
    assert_match(/omarchy-menu lies over foot/, @err.string)
    refute(@fake.sent.any? { _1.first == "move" }, "the pointer does not even go there")
  end

  def test_close_the_window_closes_the_one_in_front_by_its_address
    assert_equal 0, ask("Close the window.", "--front")
    assert_equal [['hl.dsp.window.close({ window = "address:0xb" })']], @fake.sent
    assert_equal "step 1 close the window ok\n", @out.string
    assert_equal(["0xa"], @fake.windows.map { _1["address"] })
  end

  def test_a_window_that_asks_before_it_closes_is_reported
    @fake.stays = true

    assert_equal 0, ask("close window", "--front")
    assert_equal "step 1 close the window ok, but it is still open; it may be asking something\n", @out.string
  end

  def test_nothing_goes_to_the_next_window_after_a_close
    assert_equal 1, ask("close the window then type hi", "--front")
    assert_match(/step 2 STOPPED: nothing is in front now/, @out.string)
    assert_equal 1, @fake.sent.length
  end

  def test_a_workspace_is_switched_from_an_empty_one
    @fake.front = nil
    assert_equal 0, ask("press super+2", "--front"), @out.string
    assert_equal [["tap", ["super"], 3]], @fake.sent
    assert_equal "step 1 key \"super+2\" ok\n", @out.string

    assert_equal 1, ask("press super+2 then type hi", "--front"), "nothing is there to type into"
    assert_match(/step 2 STOPPED: nothing is in front now/, @out.string)
    assert_equal 1, ask("new tab", "--front")
    assert_equal 2, @fake.sent.length
  end

  def test_nothing_is_pressed_when_another_window_is_in_front_under_the_pointer
    @reader.answers = [[["Save", 0, 0]]] * 2
    @fake.follow = { [120, 105] => "0xa" }

    assert_equal 1, command.run(%w[click-text Save])
    assert_match(/chromium came in front under the pointer; nothing was clicked/, @err.string)
    assert_empty presses
  end

  # The click opens a dialog of foot; with follow_mouse, a pointer moved back onto foot would hand it the keys.
  def opens_dialog
    @fake.on_press = lambda do
      @fake.windows += [@fake.window("0xd", "foot", 20, 0)]
      @fake.front = "0xd"
    end
    @fake.follow = { [5, 5] => "0xb", [102, 102] => "0xb" }
  end

  def test_within_a_request_the_pointer_stays_where_it_clicked
    @reader.answers = [[["Save", 0, 0]]] * 2
    opens_dialog

    assert_equal 0, ask("click Save then type hi", "--front"), @out.string
    assert_equal ["move", 120, 105, 1920, 1080], @fake.sent.select { _1.first == "move" }.last
    assert_equal "0xd", @fake.front, "the dialog the click opened has the keys"
  end

  def test_a_click_on_its_own_leaves_the_pointer_and_the_dialog_it_opened_alone
    @reader.answers = [[["Save", 0, 0]]] * 2
    opens_dialog

    assert_equal 0, command.run(%w[click-text Save]), @err.string
    assert_equal ["move", 120, 105, 1920, 1080], @fake.sent.select { _1.first == "move" }.last
    assert_equal "0xd", @fake.front, "the keys stay with the dialog, however late it came"
  end

  def test_a_text_reader_that_does_not_start_is_found_before_anything_is_sent
    @reader.dead = true

    assert_equal 5, ask("new tab then click Save", "--front")
    assert_match(/no rapidocr; nothing was sent/, @err.string)
    assert_empty @fake.sent
  end

  def test_nothing_is_clicked_when_another_app_came_in_front
    @reader.answers = [[["Save", 0, 0]]]
    @reader.while_reading = -> { @fake.front = "0xa" }

    assert_equal 1, ask("click Save", "--front")
    assert_match(/chromium is in front now/, @out.string)
    assert_empty presses
  end

  def test_a_program_warning_on_stderr_never_gets_into_its_output
    ruby = RbConfig.ruby
    assert_equal ["picture", true], Wrangle::Hyprland::RUN.call(ruby, "-e", "warn 'careful'; print 'picture'")
    assert_equal ["out: err\n", false], Wrangle::Hyprland::RUN.call(ruby, "-e", "print 'out: '; warn 'err'; exit 1")
  end

  def test_help_without_a_command_is_a_usage_error_but_asked_for_it_is_not
    assert_equal 2, command.run([])
    assert_equal 0, command.run(%w[help])
    assert_match(/wrangle here scroll NOTCHES/, @out.string)
  end

  def test_an_unknown_command_or_word_is_a_usage_error
    assert_equal 2, command.run(%w[dance])
    assert_match(/unknown: wrangle here dance/, @err.string)
    assert_equal 2, ask("press ctrl+t", "--app", "chromium", "extra")
    assert_match(/unexpected: extra; nothing was sent/, @err.string)
  end

  def test_windows_are_listed_with_none_in_front
    @fake.front = nil
    assert_equal 0, command.run(%w[windows])

    refute_match(/^\*/, @out.string)
    assert_match(/foot/, @out.string)
  end

  def test_scrolling_over_a_point_does_not_put_the_pointer_back
    assert_equal 0, command.run(%w[scroll 2 200 400]), @err.string

    assert_includes @fake.sent, ["move", 100, 200, 1920, 1080]
    refute_includes @fake.sent, ["move", 5, 5, 1920, 1080]
  end

  def test_a_desktop_that_fails_after_a_step_says_which_step
    def @fake.tap(held, code)
      @sent << ["tap", held, code]
      @locked = true
    end
    assert_equal 5, ask("press ctrl+t then press ctrl+w", "--front")

    assert_match(/\Astep 2: the screen is locked/, @err.string)
  end

  def test_a_launched_program_tells_how_it_ended
    [["true", true], ["false", false]].each do |program, well|
      assert_equal well, Wrangle::HereCommand::LAUNCH.call(program).value.success?
    end
  end

  def test_a_program_that_is_not_there_is_not_installed
    error = assert_raises(Wrangle::DriverUnavailable) { Wrangle::HereCommand::LAUNCH.call("wrangle-no-such-program") }

    assert_equal "wrangle-no-such-program is not installed", error.message
  end
end
