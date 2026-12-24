# frozen_string_literal: true

require "json"
require "open3"
require_relative "errors"
require_relative "hypr_layers"
require_relative "hypr_pictures"
require_relative "hypr_toasts"

module Wrangle
  # This Linux desktop, when it is Hyprland: its windows from hyprctl, pictures from grim, text
  # from wtype, keys and clicks from our own Wayland keyboard and pointer. Omarchy ships the tools.
  class Hyprland
    extend HyprPictures

    # A typed text goes out in pieces, so it stops soon after another window takes the keyboard.
    PIECE = 16

    # Another window came to the front. Nothing more is sent.
    class Moved < Error; end

    # Runs a program: [stdout, ok], with its stderr only when it failed, so a warning never gets into a picture.
    # Text to type goes through stdin, so it never shows in a process list.
    RUN = lambda do |*command, input: ""|
      output, errors, status = Open3.capture3(*command, stdin_data: input, binmode: true)
      [status.success? ? output : output + errors, status.success?]
    rescue SystemCallError
      raise DriverUnavailable, "#{command.first} is not installed"
    end

    # What must not change between the picture of a window and a click in it.
    SAME = %w[address at size title].freeze

    # What `pin` takes for an empty workspace; no window has this address.
    EMPTY = "none"

    # The address of the window keys go to.
    attr_reader :expected

    def initialize(run: RUN, pointer: WaylandPointer, keyboard: WaylandKeyboard, sleeper: Kernel.method(:sleep))
      @run = run
      @pointer = pointer
      @keyboard = keyboard
      @sleeper = sleeper
      @expected = nil
      @trail = []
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
      expect(window)
    end

    # Before every key and click: the screen is not locked and the same window is still in front, or a
    # dialog its app has just opened, as ctrl+s does, or the window keys went to before it, once it is closed.
    # Another window of that app, one that was there, is not.
    def check!
      unlocked!

      now = front
      expect(now) unless @expected
      raise Moved, "#{now ? now["class"] : "nothing"} is in front now" unless now && allowed?(now)

      expect(now)
    end

    # Keys go to this window, which must be the one in front now: the one a caller confirmed. EMPTY: none may be in
    # front, now or at the first key.
    def pin(address)
      now = front
      return @expected = EMPTY if address == EMPTY && now.nil?

      raise Moved, "#{now ? now["class"] : "nothing"} is in front now, not the window it was for" unless
        now && now["address"] == address

      expect(now)
    end

    # The browser that opens an address, as its desktop entry's id, or nil.
    # Omarchy's default is an entry that only starts the browser chosen there, which its own tool names.
    def default_browser
      id = desktop_id("xdg-settings", "get", "default-web-browser")
      id == "omarchy-browser" ? desktop_id("omarchy-cmd-default-browser") : id
    end

    # A super chord is the desktop's, so it also goes out from an empty workspace. Any other key needs its window.
    def key(combo)
      held, code = WaylandKeyboard.parse(combo)
      held.include?("super") && empty? ? unlocked! : check!
      tap(held, code)
      return unless held.include?("super") || (held.include?("alt") && code == WaylandKeyboard::CODES["Tab"])

      @sleeper.call(0.4) # a desktop shortcut is meant to change what is in front
      expect(front)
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

    # The front window, and a picture of it alone at full resolution in path (PPM).
    def picture_of_front(path)
      window = front or raise DriverUnavailable, "no window is in front"
      x, y = window["at"]
      width, height = window["size"]
      tool("grim", "-t", "ppm", "-g", "#{x},#{y} #{width}x#{height}", path)
      window
    end

    # A pointer over the front window goes to its top-left corner, so no button under it is lit in the next
    # picture. Only that window's own corner, so a desktop whose focus follows the mouse keeps it in front.
    def clear_pointer
      window = front
      return unless window && inside?(pointer_at, window)

      with_pointer(*window["at"]) { nil }
      @sleeper.call(0.3)
    end

    # The front window's pixels at full resolution, as in its picture: [width, height, bytes].
    def detail(window)
      x, y = window["at"]
      width, height = window["size"]
      Hyprland.ppm(tool("grim", "-t", "ppm", "-g", "#{x},#{y} #{width}x#{height}", "-"))
    end

    # Clicks a point of the desktop only while the window of the picture is still in front, where it was, looks
    # as it did then, has the very same pixels in box (of its detail), and nothing else lies over that box.
    # The pointer stays there, so a dialog the click opens keeps the keys.
    def click_in(window, spot, look:, detail:, box:, button: "left", count: 1)
      check!
      now = front
      same = now && now.values_at(*SAME) == window.values_at(*SAME)
      raise Moved, "the window moved or changed after its picture was taken; nothing was clicked" unless
        same && self.class.same?(look, self.look) && steady?(window, detail, box)

      area = on_desktop_box(window, detail, box)
      over = covering(window, area)
      raise Moved, "#{over["class"]} lies over #{window["class"]}; nothing was clicked" if over

      uncovered!(window, area)
      # Once more with the pointer there: a toast may have come, or a dock slid out.
      press_at(*spot, button:, count:, window:) { uncovered!(window, area, drawn: true) }
    end

    # Closes the window keys go to, as Omarchy's Super+W does, but by its address, so never another one. Whether
    # it is gone: an app may ask about unsaved work first.
    def close?
      check!
      address = @expected
      dispatch("hl.dsp.window.close({ window = \"address:#{address}\" })", "closewindow", "address:#{address}")
      20.times do
        return true if windows.none? { _1["address"] == address }

        @sleeper.call(0.05)
      end
      false
    end

    # x and y of the desktop as pixels of the focused monitor's picture, as `click` takes them.
    def on_picture(x, y)
      screen = monitor
      [((x - screen["x"]) * screen["scale"]).round, ((y - screen["y"]) * screen["scale"]).round]
    end

    # Turns the wheel over a point, or over the middle of the front window. With back: the pointer goes
    # back, and if the window under it took the keyboard, the scrolled one gets it again.
    def scroll(notches, over: nil, horizontal: false, back: false)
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
        pointer.move(*home, *extent) if back
      end
      focus(window) if back && front&.fetch("address") != window["address"]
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

    def wait_until(problem, seconds: 8)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
      until (found = yield)
        raise DriverUnavailable, problem if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        @sleeper.call(0.05)
      end
      found
    end

    private

    def desktop_id(*command)
      output, ok = @run.call(*command)
      output.strip.delete_suffix(".desktop") if ok && !output.strip.empty?
    rescue DriverUnavailable
      nil
    end

    def unlocked! = locked? && raise(DriverUnavailable, "the screen is locked")
    def empty? = front.nil?

    def allowed?(now)
      address = now["address"]
      return true if address == @expected
      return false unless now["pid"] == @pid

      !@known.include?(address) || (@trail.include?(address) && windows.none? { _1["address"] == @expected })
    end

    # Keys go to this window, and the windows there when it was first chosen are not new. Looking again while
    # it is still in front must not add to them: a dialog can be listed a moment before it takes the keys.
    def expect(window)
      address = window&.fetch("address")
      return if address && address == @expected

      @expected = address
      @trail |= [@expected].compact
      @pid = window&.fetch("pid")
      @known = windows.map { _1["address"] }
    end

    def tap(held, code) = @keyboard.open { _1.tap(held, code) }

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

    # The very same pixels in box, or again a moment later: a text cursor next to the name may blink.
    def steady?(window, detail, box)
      return true if self.class.same_within?(detail, self.detail(window), box)

      @sleeper.call(0.6)
      self.class.same_within?(detail, self.detail(window), box)
    end

    # box [x, y, w, h] of the window's picture as [x, y, w, h] of the desktop.
    def on_desktop_box(window, detail, box)
      scale = detail[0].fdiv(window["size"][0])
      [window["at"][0] + (box[0] / scale), window["at"][1] + (box[1] / scale), box[2] / scale, box[3] / scale]
    end

    # Another window drawn over area: pinned, on a special workspace that shows, or floating on a workspace
    # that shows over a tiled window. Hyprland raises the floating window in front, and a fullscreen one
    # hides the floating ones.
    def covering(window, area)
      shown = monitors.map { _1.dig("activeWorkspace", "id") }
      special = monitors.filter_map { _1.dig("specialWorkspace", "id") } - [0]
      above = !window["floating"] && !fullscreen?(window)
      windows.find do |other|
        place = other.dig("workspace", "id")
        next false if other["address"] == window["address"] || other["hidden"]
        next false unless other["pinned"] || special.include?(place) || (above && other["floating"] &&
                                                                       shown.include?(place))

        overlap?(area, [*other["at"], *other["size"]])
      end
    end

    # Raises when a notification, launcher or on-screen display lies over area. With drawn: also when one that is
    # larger than what it shows (HyprLayers) draws something there.
    def uncovered!(window, area, drawn: false)
      layers = overlays(window, area)
      return if layers.empty?

      layer = HyprLayers.solid(layers, area, monitors.to_h do |screen|
        [screen["name"], [screen.values_at("x", "y"), layout_size(screen)]]
      end)
      layer ||= layers.first if drawn && !bare?(window, area, layers)
      raise Moved, "#{layer["namespace"]} lies over #{window["class"]}; nothing was clicked" if layer
    end

    def on_levels(screen, levels) = screen["levels"].values_at(*levels).compact.flatten

    # The layers on top at area, each with its monitor's name, or only the overlay ones over a fullscreen window.
    def overlays(window, area)
      levels = fullscreen?(window) ? %w[3] : %w[2 3]
      ask("layers").flat_map { |name, screen| on_levels(screen, levels).map { _1.merge("monitor" => name) } }
                   .select { |layer| overlap?(area, layer.values_at("x", "y", "w", "h")) }
    end

    # Whether the screen shows only the window around area, now or in a moment: the page may move between the two
    # pictures. A grim that cannot take the window's own picture (before 1.5) proves nothing, so the answer is no.
    def bare?(window, area, layers)
      toasts = layers.select { _1["namespace"] == HyprToasts::LAYER }.map { HyprToasts.new(_1, window, beside(window)) }
      3.times do |turn|
        @sleeper.call(0.2) if turn.positive?
        seen = Hash.new { |all, one| all[one] = both_pictures(one) }
        return false unless seen[window]
        return true if HyprLayers.bare?(window, area, *seen[window]) && toasts.all? { _1.clear?(area, seen) }
      end
      false
    end

    # A window's own picture and the screen where it is, or nil.
    def both_pictures(window)
      alone, ok = @run.call("grim", "-t", "ppm", "-T", window["stableId"].to_s, "-")
      [Hyprland.ppm(alone), detail(window)] if ok
    end

    # The other windows that show; a fullscreen or maximised one hides them.
    def beside(window)
      return [] unless [0, false, nil].include?(window["fullscreen"])

      shown = monitors.flat_map { [_1.dig("activeWorkspace", "id"), _1.dig("specialWorkspace", "id")] } - [0, nil]
      windows.select do |other|
        other["address"] != window["address"] && !other["hidden"] &&
          (other["pinned"] || shown.include?(other.dig("workspace", "id")))
      end
    end

    # Two [x, y, w, h].
    def overlap?(one, other)
      [0, 1].all? { |at| other[at] < one[at] + one[at + 2] && one[at] < other[at] + other[at + 2] }
    end

    def inside?(spot, window)
      spot.zip(window["at"], window["size"]).all? { |at, start, size| at.between?(start, start + size - 1) }
    end

    # With window: nothing is pressed unless it is in front once the pointer is there. The block may refuse then too.
    def press_at(*spot, button:, count:, window: nil)
      with_pointer(*spot) do |pointer|
        yield if block_given?
        if window && front&.fetch("address") != window["address"]
          raise Moved, "#{front&.fetch("class") || "nothing"} came in front under the pointer; nothing was clicked"
        end

        count.times do
          pointer.press(button)
          @sleeper.call(0.03)
          pointer.release(button)
          @sleeper.call(0.05)
        end
      end
    end

    # Hyprland says 0 for not at all, 1 for maximised, under which the bar and popups still show, and 2 or 3
    # for the whole screen. Ruby takes 0 for true.
    def fullscreen?(window)
      mode = window["fullscreen"]
      mode == true || (mode.is_a?(Integer) && mode.anybits?(2))
    end

    # A monitor turned a quarter shows its width as height, as its screenshot does.
    def span(screen) = screen.values_at("width", "height").then { screen["transform"].to_i.odd? ? _1.reverse : _1 }

    def layout_size(screen) = span(screen).map { _1 / screen["scale"] }

    def on_desktop(x, y)
      screen = monitor
      width, height = span(screen)
      raise ArgumentError, "#{x},#{y} is outside the #{width}x#{height} screen" unless
        x.between?(0, width - 1) && y.between?(0, height - 1)

      [screen["x"] + (x / screen["scale"]).round, screen["y"] + (y / screen["scale"]).round]
    end

    def extent
      monitors.map { |m| layout_size(m).then { |w, h| [m["x"] + w, m["y"] + h] } }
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
