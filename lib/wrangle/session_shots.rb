# frozen_string_literal: true

require "tmpdir"
require_relative "annotator"
require_relative "secret_masking"

module Wrangle
  # Screenshots of a Safari session, with each action's ref drawn on its control.
  module SessionShots
    include SecretMasking

    ZOOM_PADDING = 12 # CSS pixels around a control in a close-up, so its label and edges show

    private

    # A picture of the window. Unless asked for a plain one, it is taken right after a fresh look,
    # with every action's ref drawn on its control, and the reply carries that same list so the
    # numbers in the picture and the numbers in the text agree.
    def screenshot(request)
      path = request["path"]
      path = File.join(File.dirname(@socket_path.to_s), "shots", "#{Time.now.strftime("%Y%m%d-%H%M%S")}.png") if
        path.nil? || path.to_s.empty?
      before = @page
      @page = @session.observe
      shot = @session.screenshot(path)
      masked = mask_secrets(path, shot["frame"])
      return shot.merge("masked" => masked) if request["annotate"] == false
      # A close-up is cut from the masked picture, so it can never show what the full one hides.
      return zoom(request, path, shot).merge("masked" => masked) if request["ref"] || request["region"]

      numbered(path, shot, before).merge("masked" => masked)
    end

    # The picture again with every action's ref drawn on its control, and the fresh list beside it.
    def numbered(path, shot, before)
      annotated = shot.merge("raw_path" => path, "path" => path.sub(/(\.png)?\z/, "-refs.png"))
      size = Annotator.png_size(path)
      drawn = Annotator.annotate(path, annotated["path"], boxes(@page, shot["frame"], size), size:)
      annotated.merge("marked" => drawn).merge(describe(before, @page))
    end

    # A close-up of one control (by ref) or one area (fractions of the window: left, top, width,
    # height), sharp and enlarged, for small print, a puzzle image or a map. Reading closer this way
    # leaves the page and the browser's settings, zoom included, as they were.
    def zoom(request, path, shot)
      size = Annotator.png_size(path)
      box = request["ref"] ? ref_box(Integer(request["ref"]), shot["frame"], size) : region_box(request["region"], size)
      output = path.sub(/(\.png)?\z/, "-zoom.png")
      area = Annotator.crop(path, output, box, size:)
      shot.merge("path" => output, "raw_path" => path, "zoom" => area)
    end

    def color(request)
      ref = Integer(request["ref"]) if request["ref"]
      region = request["region"]
      raise ArgumentError, "color needs exactly one of --ref or --region" if ref.nil? == region.nil?

      Dir.mktmpdir("wrangle-color") do |dir|
        path = File.join(dir, "window.png")
        shot = screenshot("path" => path, "annotate" => false)
        size = Annotator.png_size(path)
        box = ref ? ref_box(ref, shot["frame"], size, padding: 0) : region_box(region, size)
        result = {}
        result["page"] = @session.colors(@page["actions"][ref - 1].fetch("node")) if ref
        result["pixels"] = Annotator.colors(path, box, size:)
        result
      end
    end

    def ref_box(ref, frame, size, padding: ZOOM_PADDING)
      action = @page["actions"][ref - 1] if ref.positive?
      rect = action && action["rect"]
      raise ArgumentError, "No ref #{ref} with a place on screen in the latest list; observe again" unless rect

      scale, left, top = placement(@page, frame, size.first.to_f)
      { "ref" => ref, "x" => (rect["x"] + left - padding) * scale, "y" => (rect["y"] + top - padding) * scale,
        "w" => (rect["w"] + (2 * padding)) * scale, "h" => (rect["h"] + (2 * padding)) * scale }
    end

    def region_box(region, size)
      parts = region.is_a?(Array) ? region : region.to_s.split(",")
      left, top, width, height = parts.map { Float(_1, exception: false) }
      fractions = [left, top, width, height]
      unless parts.length == 4 && fractions.all? { _1&.between?(0, 1) } && width.positive? && height.positive?
        raise ArgumentError, "region is left,top,width,height as fractions of the window, e.g. 0.25,0.4,0.5,0.3"
      end

      { "ref" => 0, "x" => left * size[0], "y" => top * size[1], "w" => width * size[0], "h" => height * size[1] }
    end

    # Blacks out every secret on screen in the PNG itself, before its path leaves this process, so
    # neither the plain picture nor the numbered one shows a key the text replies only name. The
    # secrets are the ones in this observation (the on-screen text, labels and field values).
    def mask_secrets(path, frame)
      mask_by_dom(path, frame) + mask_by_ocr(path)
    end

    # Where the page itself draws each secret in this observation (on-screen text, labels and field
    # values), covered exactly.
    def mask_by_dom(path, frame)
      vault.redact(@page)
      values = vault.values
      return 0 if values.empty?

      size = Annotator.png_size(path)
      scale, left, top = placement(@page, frame, size.first.to_f)
      masks = @session.secret_rects(values).map do |rect|
        { "ref" => rect["index"].to_i + 1, "mask" => true, "x" => (rect["x"] + left) * scale,
          "y" => (rect["y"] + top) * scale, "w" => rect["w"] * scale, "h" => rect["h"] * scale }
      end
      masks.empty? ? 0 : Annotator.annotate(path, path, masks, size:)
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
