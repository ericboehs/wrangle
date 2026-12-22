# frozen_string_literal: true

require "json"
require "open3"
require_relative "errors"

module Wrangle
  # This Linux desktop, when it is Hyprland: its windows from hyprctl, pictures from grim, text
  # from wtype, keys and clicks from our own Wayland keyboard and pointer. Omarchy ships the tools.
  class Hyprland
    # A typed text goes out in pieces, so it stops soon after another window takes the keyboard.
    PIECE = 16

    # Another window came to the front. Nothing more is sent.
    class Moved < Error; end

    # Runs a program: [stdout, ok]. Text to type goes through stdin, so it never shows in a process list.
    RUN = lambda do |*command, input: ""|
      output, status = Open3.capture2e(*command, stdin_data: input, binmode: true)
      [output, status.success?]
    rescue SystemCallError
      raise DriverUnavailable, "#{command.first} is not installed"
    end

    # What must not change between the picture of a window and a click in it.
    SAME = %w[address at size title].freeze

    attr_accessor :expected

    def initialize(run: RUN, pointer: WaylandPointer, keyboard: WaylandKeyboard, sleeper: Kernel.method(:sleep))
      @run = run
      @pointer = pointer
      @keyboard = keyboard
      @sleeper = sleeper
      @expected = nil
    end

    def windows = ask("clients").select { _1["mapped"] }
    def front = ask("activewindow").then { _1["address"] && _1 }
    def locked? = ask("locked")["locked"] == true
    def monitors = ask("monitors")
    def monitor = monitors.find { _1["focused"] } || monitors.first
    def pointer_at = ask("cursorpos").values_at("x", "y")

    def focus(window)
      address = window["address"]
      dispatch("hl.dsp.focus({ window = \"address:#{address}\" })", "focuswindow", "address:#{address}")
      wait_until("#{window["class"]} did not come to the front") { front&.fetch("address") == address }
      @expected = window["pid"]
    end

    # Before every key and click: the screen is not locked and the same app is still in front.
    def check!
      raise DriverUnavailable, "the screen is locked" if locked?

      now = front
      @expected ||= now && now["pid"]
      return if now && now["pid"] == @expected

      raise Moved, "#{now ? now["class"] : "nothing"} is in front now"
    end

    def key(combo)
      held, code = WaylandKeyboard.parse(combo)
      check!
      tap(held, code)
      return unless held.include?("super") || (held.include?("alt") && code == WaylandKeyboard::CODES["Tab"])

      @sleeper.call(0.4) # a desktop shortcut is meant to change what is in front
      @expected = front&.fetch("pid")
    end

    def type(text)
      text.scan(/\n|\t|[^\n\t]{1,#{PIECE}}/) do |piece|
        check!
        case piece
        when "\n" then tap([], WaylandKeyboard::CODES["Return"])
        when "\t" then tap([], WaylandKeyboard::CODES["Tab"])
        else tool("wtype", "-", input: piece)
        end
      end
    end

    # x and y are pixels of the focused monitor, as in its screenshot.
    def click(x, y, button: "left", count: 1)
      check!
      press_at(*on_desktop(x, y), button:, count:)
    end

    # The front window, and a picture of it alone at full resolution in path (PNG).
    def picture_of_front(path)
      window = front or raise DriverUnavailable, "no window is in front"
      x, y = window["at"]
      width, height = window["size"]
      tool("grim", "-t", "png", "-l", "1", "-g", "#{x},#{y} #{width}x#{height}", path)
      window
    end

    # Clicks a point of the desktop only while the window of the picture is still in front, where it was, and
    # looks as it did then.
    def click_in(window, spot, look:, button: "left", count: 1)
      check!
      now = front
      same = now && now.values_at(*SAME) == window.values_at(*SAME)
      raise Moved, "the window moved or changed after its picture was taken; nothing was clicked" unless
        same && self.class.same?(look, self.look)

      home = pointer_at
      press_at(*spot, button:, count:) { |pointer| pointer.move(*park(window, home), *extent) }
    end

    # Turns the wheel over a point, or over the middle of the front window, and puts the pointer back.
    def scroll(notches, over: nil, horizontal: false)
      check!
      window = front
      spot = over ? on_desktop(*over) : window["at"].zip(window["size"]).map { |start, size| start + (size / 2) }
      home = pointer_at
      with_pointer(*spot) do |pointer|
        notches.abs.times do
          pointer.scroll(notches.positive? ? 1 : -1, horizontal:)
          @sleeper.call(0.012)
        end
        pointer.finish
        pointer.move(*home, *extent) unless over
      end
    end

    # A picture of the focused monitor: PNG, or JPEG for a path that ends in .jpg.
    def screenshot(path)
      kind = path.match?(/\.jpe?g\z/i) ? %w[-t jpeg -q 85] : %w[-t png -l 1]
      tool("grim", *kind, "-o", monitor["name"], path)
      path
    end

    # The front window's pixels, coarsely: enough to tell whether it looks the same.
    def look
      window = front or return
      x, y = window["at"]
      width, height = window["size"]
      picture = tool("grim", "-t", "ppm", "-s", "0.5", "-g", "#{x},#{y} #{width}x#{height}", "-")
      picture.b.bytes.each_slice(31).map(&:first)
    end

    # More than a blinking cursor.
    def self.same?(before, after)
      return false unless before && after && before.length == after.length

      before.zip(after).count { |a, b| (a - b).abs > 8 } * 200 <= before.length
    end

    def wait_until(problem, seconds: 8)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
      until (found = yield)
        raise DriverUnavailable, problem if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        @sleeper.call(0.05)
      end
      found
    end

    private

    # The layout of the desktop's main keyboard, so a shortcut means what it means when typed.
    def layout
      board = ask("devices").fetch("keyboards", []).find { _1["main"] } || {}
      index = board["active_layout_index"].to_i
      { layout: board["layout"].to_s.split(",")[index], variant: board["variant"].to_s.split(",")[index] }
    end

    def tap(held, code) = @keyboard.open(**layout) { _1.tap(held, code) }

    def ask(what)
      output, ok = @run.call("hyprctl", what, "-j")
      raise DriverUnavailable, "hyprctl does not answer; this needs a Hyprland desktop" unless ok

      JSON.parse(output.dup.force_encoding("UTF-8"))
    rescue JSON::ParserError
      raise DriverUnavailable, "hyprctl #{what} did not answer: #{output.to_s.strip[0, 120]}"
    end

    # Hyprland 0.55 and later take Lua; older ones a word and its argument.
    def dispatch(lua, *words)
      output, ok = @run.call("hyprctl", "dispatch", lua)
      return if ok && output.strip == "ok"

      @run.call("hyprctl", "dispatch", *words)
    end

    def tool(*command, input: "")
      output, ok = @run.call(*command, input:)
      raise DriverUnavailable, "#{command.first} failed: #{output.strip[0, 160]}" unless ok

      output
    end

    def press_at(*spot, button:, count:)
      with_pointer(*spot) do |pointer|
        count.times do
          pointer.press(button)
          @sleeper.call(0.03)
          pointer.release(button)
          @sleeper.call(0.05)
        end
        yield pointer if block_given?
      end
    end

    # Where the pointer goes after a click by name, so the button under it does not stay lit, which hides its
    # text from the next picture: back where it was when that is on the window, else the window's corner, so
    # a desktop whose focus follows the mouse keeps this window in front.
    def park(window, home)
      inside = home.zip(window["at"], window["size"]).all? { |at, start, size| at.between?(start, start + size - 1) }
      inside ? home : window["at"].map { _1 + 2 }
    end

    def on_desktop(x, y)
      screen = monitor
      raise ArgumentError, "#{x},#{y} is outside the #{screen["width"]}x#{screen["height"]} screen" unless
        x.between?(0, screen["width"] - 1) && y.between?(0, screen["height"] - 1)

      [screen["x"] + (x / screen["scale"]).round, screen["y"] + (y / screen["scale"]).round]
    end

    def extent
      monitors.map { |m| [m["x"] + (m["width"] / m["scale"]), m["y"] + (m["height"] / m["scale"])] }
              .transpose.map { |ends| ends.max.round }
    end

    # Nothing is pressed until Hyprland says the pointer is where it should be.
    def with_pointer(x, y)
      @pointer.open do |pointer|
        pointer.move(x, y, *extent)
        pointer.finish
        @sleeper.call(0.05)
        there = pointer_at
        raise DriverUnavailable, "the pointer went to #{there.join(",")} instead of #{x},#{y}; nothing was pressed" if
          (there[0] - x).abs > 2 || (there[1] - y).abs > 2

        yield pointer
      end
    end
  end
end
