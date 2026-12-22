# frozen_string_literal: true

require "tmpdir"
require_relative "errors"

module Wrangle
  # Clicks a name on the front window of a Hyprland desktop: a picture of that window alone, its text read
  # with a small picture first and the full one only when the name is not found, and a click in the middle of
  # the name. It clicks only when the name is there once, and the window has not moved or changed since.
  class TextClick
    # The name is not there, or more than once. Nothing was clicked.
    class NotThere < Error; end

    # Longer side of the picture the text is looked for in first; most labels are big enough for it.
    QUICK = 960

    def initialize(desktop:, reader:)
      @desktop = desktop
      @reader = reader
    end

    # Where it clicked: [x, y] on the desktop.
    def click(name, button: "left", count: 1)
      @desktop.check!
      Dir.mktmpdir("wrangle-text") do |dir|
        path = File.join(dir, "front.png")
        window = @desktop.picture_of_front(path)
        look = @desktop.look
        width, height = TextClick.png_size(path)
        match = find(name, path, [width, height].max, window)
        spot = middle(match, window, width.fdiv(window["size"][0]))
        @desktop.click_in(window, spot, look:, button:, count:)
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

    def find(name, path, full, window)
      read = []
      (full > QUICK ? [QUICK, full] : [QUICK]).each do |side|
        read = @reader.read(path, side:)
        verdict, found = TextMatch.choose(name, read)
        return found if verdict == :found
        raise NotThere, twice(name, found) if verdict == :twice
      end
      seen = read.first(8).map { _1["text"].inspect }.join(", ")
      raise NotThere, "no #{name.inspect} in the front window (#{window["class"]}); nothing was clicked" \
                      "#{"; it reads #{seen}" unless seen.empty?}"
    end

    def twice(name, found)
      places = found.first(4).map { |m| "#{m["text"].inspect} at #{m["x"]},#{m["y"]}" }.join(", ")
      "#{name.inspect} is there #{found.length} times (#{places}, in pixels of the window); nothing was clicked"
    end
  end
end
