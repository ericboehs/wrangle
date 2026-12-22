# frozen_string_literal: true

require "test_helper"

# `wrangle here` and `wrangle do` on a Linux desktop, with hyprctl, wtype, grim and the pointer replaced.
class HereCommandTest < Minitest::Test
  # Answers like a Hyprland desktop, and writes down what it was told to do.
  class FakeDesktop
    attr_reader :sent, :layout
    attr_accessor :windows, :front, :locked, :pointer, :steal_after, :looks

    def initialize
      @sent = []
      @windows = [window("0xa", "chromium", 10, 1), window("0xb", "foot", 20, 0)]
      @front = "0xb"
      @locked = false
      @pointer = [5, 5]
    end

    def window(address, name, pid, order)
      { "address" => address, "class" => name, "initialClass" => name, "pid" => pid, "mapped" => true, "title" => "T",
        "focusHistoryID" => order, "at" => [100, 100], "size" => [800, 600], "workspace" => { "name" => "1" } }
    end

    def call(*command, input: "")
      case command.first
      when "hyprctl" then [hyprctl(*command.drop(1)), true]
      when "grim" then [grim(command), true]
      else
        @sent << (input.empty? ? command : [*command, input])
        @front = "0xa" if steal_after == @sent.length
        ["", true]
      end
    end

    # A coarse look, or a PNG of the window as wide as its monitor's pixels.
    def grim(command)
      return looks&.shift || "P6 picture" if command.last == "-"

      @sent << command
      if command.include?("-g")
        width, height = command[command.index("-g") + 1][/\d+x\d+/].split("x").map { Integer(_1) * 2 }
        File.binwrite(command.last, "\x89PNG\r\n\x1A\n\0\0\0\rIHDR".b + [width, height].pack("NN"))
      end
      ""
    end

    def hyprctl(what, argument)
      return dispatch(argument) if what == "dispatch"

      JSON.generate(
        case what
        when "clients" then @windows
        when "activewindow" then @windows.find { _1["address"] == @front } || {}
        when "locked" then { "locked" => @locked }
        when "cursorpos" then { "x" => @pointer[0], "y" => @pointer[1] }
        when "devices" then { "keyboards" => [{ "main" => true, "layout" => "us,de", "active_layout_index" => 1 }] }
        else [{ "name" => "V-1", "width" => 3840, "height" => 2160, "scale" => 2.0, "x" => 0, "y" => 0,
                "focused" => true }]
        end
      )
    end

    def dispatch(lua)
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
      @front = "0xa" if steal_after == @sent.length
    end

    def finish = nil
    def move(x, y, *extent) = (@pointer = [x, y]) && (@sent << ["move", x, y, *extent])
    def press(button) = @sent << ["press", button]
    def release(button) = @sent << ["release", button]
    def scroll(notches, horizontal:) = @sent << ["scroll", notches, horizontal]
  end

  # Stands in for ScreenText: answers each read with the next list of lines.
  class FakeReader
    attr_reader :sides
    attr_accessor :answers, :missing, :while_reading

    def initialize(*answers)
      @answers = answers
      @sides = []
    end

    def ensure! = missing && raise(Wrangle::DriverUnavailable, "clicking by name needs a text reader: pip install")
    def close = nil

    def read(_path, side:)
      @sides << side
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
    launch = lambda do |*words|
      @launched << words
      @fake.windows += [@fake.window("0xc", "new", 30, 0)]
    end
    Wrangle::HereCommand.new(desktop:, entries: Wrangle::DesktopEntries.new([@apps]), launch:, sleeper: ->(_) {},
                             out: @out, err: @err, input: StringIO.new("from stdin"), reader: @reader)
  end

  def ask(request, *argv) = command.steps(Wrangle::Instant.new(here: true, linux: true).steps(request), argv)

  def test_shortcuts_are_the_linux_ones_and_go_to_the_named_app
    assert_equal 0, ask("new tab then type hi", "--app", "Chromium")
    assert_equal "0xa", @fake.front
    assert_equal [["tap", ["ctrl"], 20], ["wtype", "-", "hi"]], @fake.sent
    assert_equal({ layout: "de", variant: nil }, @fake.layout)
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
    assert_equal ["grim", "-t", "png", "-l", "1", "-g", "100,100 800x600"], @fake.sent.first[0..-2]
    assert_equal(["move", 220, 155, 1920, 1080], @fake.sent.find { _1.first == "move" })
    assert_equal [%w[press left]], presses
    assert_equal [960], @reader.sides
    assert_equal "step 1 click \"Save\" ok at 220,155\n", @out.string
  end

  def test_the_full_picture_is_read_only_when_the_small_one_has_no_such_name
    @reader.answers = [[["Sav", 0, 0]], [["Save", 0, 0]]]

    assert_equal 0, command.run(["click-text", "Save", "--button", "right"]), @err.string
    assert_equal [960, 1600], @reader.sides
    assert_equal [%w[press right]], presses
    assert_match(/clicked "Save" at 120,105/, @out.string)
  end

  def test_double_and_right_clicks_by_name
    @reader.answers = [[["Save", 0, 0]], [["Save", 0, 0]]]

    assert_equal 0, ask("double click Save then right click Save", "--front"), @err.string
    assert_equal [%w[press left], %w[press left], %w[press right]], presses
    assert_match(/step 1 double click "Save" ok.*\nstep 2 right click "Save" ok/, @out.string)
  end

  def test_a_name_that_is_there_twice_or_not_at_all_stops_the_batch
    @reader.answers = [[["Twin", 0, 0], ["Twin", 0, 300]]]

    assert_equal 1, ask("click Twin then type hi", "--front")
    assert_match(/step 1 STOPPED: "Twin" is there 2 times \("Twin" at 0,0, "Twin" at 0,300/, @out.string)

    @reader.answers = [[], [["Cancel", 0, 0]]]
    assert_equal 1, ask("click Save then type hi", "--front")
    assert_match(/STOPPED: no "Save" in the front window \(foot\); nothing was clicked; it reads "Cancel"/, @out.string)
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
    @reader.answers = [[["Save", 0, 0]], [["Save", 0, 0]]]
    @reader.while_reading = -> { @fake.windows.last["at"] = [110, 100] }

    assert_equal 1, command.run(%w[click-text Save])
    assert_match(/moved or changed after its picture was taken; nothing was clicked/, @err.string)

    @reader.while_reading = nil
    @fake.looks = ["P6 picture", "P6 #{"\xFF" * 400}".b]
    assert_equal 1, command.run(%w[click-text Save])
    assert_empty presses
  end

  def test_nothing_is_clicked_when_another_app_came_in_front
    @reader.answers = [[["Save", 0, 0]]]
    @reader.while_reading = -> { @fake.front = "0xa" }

    assert_equal 1, ask("click Save", "--front")
    assert_match(/chromium is in front now/, @out.string)
    assert_empty presses
  end
end
