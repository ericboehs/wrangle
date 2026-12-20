# frozen_string_literal: true

require_relative "annotator"

module Wrangle
  # Screenshots of a Safari session, with each action's ref drawn on its control.
  module SessionShots
    private

    # A picture of the window. Unless asked for a plain one, it is taken right after a fresh look,
    # with every action's ref drawn on its control, and the reply carries that same list so the
    # numbers in the picture and the numbers in the text agree.
    def screenshot(request)
      path = request["path"]
      path = File.join(File.dirname(@socket_path.to_s), "shots", "#{Time.now.strftime("%Y%m%d-%H%M%S")}.png") if
        path.nil? || path.to_s.empty?
      return @session.screenshot(path) if request["annotate"] == false

      before = @page
      @page = @session.observe
      shot = @session.screenshot(path)
      annotated = shot.merge("raw_path" => path, "path" => path.sub(/(\.png)?\z/, "-refs.png"))
      drawn = Annotator.annotate(path, annotated["path"], boxes(@page, shot["frame"], Annotator.png_size(path)),
                                 size: Annotator.png_size(path))
      annotated.merge("marked" => drawn).merge(describe(before, @page))
    end

    # Each action's rectangle, from the page's CSS pixels to the screenshot's pixels. A window shot
    # has the toolbar above the page; a viewport shot is the page alone.
    def boxes(page, frame, size)
      scale, left, top = placement(page, frame, size.first.to_f)
      # One box per control, numbered with its first ref: a field's fill, open, and Enter all share
      # it, and the list says which of them that number leads.
      seen = {}
      page["actions"].each_with_index.filter_map do |action, index|
        rect = action["rect"]
        next if rect.nil? || seen[action["node"]]

        seen[action["node"]] = true
        { "ref" => index + 1, "x" => (rect["x"] + left) * scale, "y" => (rect["y"] + top) * scale,
          "w" => rect["w"] * scale, "h" => rect["h"] * scale }
      end
    end

    # Pixels per CSS pixel, and where the page's top-left sits in the picture.
    def placement(page, frame, width)
      return [width / page["w"].to_f, 0, 0] unless frame == "window" && page["ow"].to_f.positive?

      [width / page["ow"].to_f, (page["ow"] - page["w"]) / 2.0, page["oh"] - page["h"]]
    end
  end
end
