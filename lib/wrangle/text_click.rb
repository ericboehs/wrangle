# frozen_string_literal: true

require "tmpdir"
require_relative "errors"

module Wrangle
  # Clicks a name on the front window of a Hyprland desktop: a picture of that window alone, its text read
  # once, and a click in the middle of the name. It clicks only when the name is there once, the window held
  # still while its picture was taken, and it has not moved or changed since.
  class TextClick
    # The name is not there, or more than once. Nothing was clicked.
    class NotThere < Error; end

    # Pixels around the name that must not change either.
    MARGIN = 4

    def initialize(desktop:, reader:)
      @desktop = desktop
      @reader = reader
    end

    # Where it clicked: [x, y] on the desktop. The pointer stays there.
    def click(name, button: "left", count: 1)
      @desktop.check!
      Dir.mktmpdir("wrangle-text") do |dir|
        path = File.join(dir, "front.ppm")
        window, look, detail = still_picture(path)
        scale = detail[0].fdiv(window["size"][0])
        match = find(name, path, window, scale)
        spot = middle(match, window, scale)
        @desktop.click_in(window, spot, look:, detail:, box: box(match), button:, count:)
        spot
      end
    end

    # The middle of the name on the desktop. The picture has the monitor's pixels; the desktop counts in layout ones.
    def middle(match, window, scale)
      x, y = window["at"]
      [x + ((match["x"] + (match["w"] / 2.0)) / scale).round, y + ((match["y"] + (match["h"] / 2.0)) / scale).round]
    end

    private

    # A look before and after the picture, which must be the same: a window caught sliding in or opening is not.
    def still_picture(path)
      @desktop.clear_pointer
      look = @desktop.look
      window = @desktop.picture_of_front(path)
      detail = Hyprland.ppm(File.binread(path))
      raise Hyprland::Moved, "the window was still changing while its picture was taken; nothing was clicked" unless
        Hyprland.same?(look, @desktop.look)

      [window, look, detail]
    end

    def box(match) = [match["x"] - MARGIN, match["y"] - MARGIN, match["w"] + (2 * MARGIN), match["h"] + (2 * MARGIN)]

    def find(name, path, window, scale)
      read = @reader.read(path)
      verdict, match = TextMatch.choose(name, read)
      return match if verdict == :found
      raise NotThere, twice(name, match, window, scale) if verdict == :twice

      seen = read.first(8).map { _1["text"].inspect }.join(", ")
      raise NotThere, "no #{name.inspect} in the front window (#{window["class"]}); nothing was clicked" \
                      "#{"; it reads #{seen}" unless seen.empty?}"
    end

    # The places as pixels of the monitor's picture, as `wrangle here click X Y` takes them.
    def twice(name, found, window, scale)
      places = found.first(4).map do |match|
        "#{match["text"].inspect} at #{@desktop.on_picture(*middle(match, window, scale)).join(",")}"
      end
      "#{name.inspect} is there #{found.length} times (#{places.join(", ")}, in pixels of the screenshot); " \
        "nothing was clicked"
    end
  end
end
