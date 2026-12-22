# frozen_string_literal: true

require "test_helper"

# `wrangle here` and `wrangle do` on a Linux desktop, with hyprctl, wtype, grim and the pointer replaced.
class HereCommandTest < Minitest::Test
  # Answers like a Hyprland desktop, and writes down what it was told to do.
  class FakeDesktop
    attr_reader :sent, :layout
    attr_accessor :windows, :front, :locked, :pointer, :steal_after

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
      when "grim" then [command.last == "-" ? "P6 picture" : "", @sent << command]
      else
        @sent << (input.empty? ? command : [*command, input])
        @front = "0xa" if steal_after == @sent.length
        ["", true]
      end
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

  def setup
    super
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
                             out: @out, err: @err, input: StringIO.new("from stdin"))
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
    { ["new tab"] => /--app NAME, or --front/, ["new tab then click Save", "--front"] => /cannot click by name/,
      ["new tab", "--app", "Hidden"] => /no app named "Hidden"/, ["new tab", "--app", "x", "--front"] => /not both/ }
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
end
