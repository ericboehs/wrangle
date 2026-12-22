# frozen_string_literal: true

require "tmpdir"
require_relative "errors"

module Wrangle
  # Clicks a name on the front window of a Hyprland desktop: a picture of that window alone, its text read
  # with a small picture first and then the full one, and a click in the middle of the name. It clicks only
  # when the name is there once, the window held still while its picture was taken, and it has not moved or
  # changed since.
  class TextClick
    # The name is not there, or more than once. Nothing was clicked.
    class NotThere < Error; end

    # Longer side of the picture the text is looked for in first; most labels are big enough for it.
    QUICK = 960
    # Pixels around the name that must not change either.
    MARGIN = 4

    def initialize(desktop:, reader:)
      @desktop = desktop
      @reader = reader
    end

    # Where it clicked: [x, y] on the desktop. With back: the pointer leaves the button afterwards.
    def click(name, button: "left", count: 1, back: false)
      @desktop.check!
      Dir.mktmpdir("wrangle-text") do |dir|
        path = File.join(dir, "front.png")
        window, look, detail = still_picture(path)
        width, height = TextClick.png_size(path)
        raise Hyprland::Moved, "the window changed size while its picture was taken; nothing was clicked" unless
          detail[0, 2] == [width, height]

        scale = width.fdiv(window["size"][0])
        match = find(name, path, [width, height].max, window, scale)
        spot = middle(match, window, scale)
        @desktop.click_in(window, spot, look:, detail:, box: box(match), button:, count:, back:)
        spot
      end
    end

    # The middle of the name on the desktop. The picture has the monitor's pixels; the desktop counts in layout ones.
    def middle(match, window, scale)
      x, y = window["at"]
      [x + ((match["x"] + (match["w"] / 2.0)) / scale).round, y + ((match["y"] + (match["h"] / 2.0)) / scale).round]
    end

    def self.png_size(path)
      head = File.binread(path, 24)
      raise DriverUnavailable, "the picture of the window is not a PNG" unless head&.start_with?("\x89PNG".b)

      head[16, 8].unpack("NN")
    end

    private

    # A look before and after the picture, which must be the same: a window caught sliding in or opening is not.
    def still_picture(path)
      look = @desktop.look
      window = @desktop.picture_of_front(path)
      detail = @desktop.detail(window)
      raise Hyprland::Moved, "the window was still changing while its picture was taken; nothing was clicked" unless
        Hyprland.same?(look, @desktop.look)

      [window, look, detail]
    end

    def box(match) = [match["x"] - MARGIN, match["y"] - MARGIN, match["w"] + (2 * MARGIN), match["h"] + (2 * MARGIN)]

    # The quick read finds most names; the full one, when there is one, makes sure a small second copy is not missed.
    def find(name, path, full, window, scale)
      read = []
      found = []
      (full > QUICK ? [QUICK, full] : [QUICK]).each do |side|
        read = @reader.read(path, side:)
        verdict, match = TextMatch.choose(name, read)
        raise NotThere, twice(name, match, window, scale) if verdict == :twice

        found << match if verdict == :found
      end
      return found.last if found.any? && (found.one? || overlap?(*found))
      raise NotThere, twice(name, found, window, scale) if found.any?

      seen = read.first(8).map { _1["text"].inspect }.join(", ")
      raise NotThere, "no #{name.inspect} in the front window (#{window["class"]}); nothing was clicked" \
                      "#{"; it reads #{seen}" unless seen.empty?}"
    end

    def overlap?(one, other)
      %w[x y].zip(%w[w h]).all? do |at, size|
        other[at] < one[at] + one[size] && one[at] < other[at] + other[size]
      end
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
