# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"

require_relative "errors"
require_relative "swift_tool"

module Wrangle
  # Draws each candidate's ref onto a screenshot, so a model looking at the picture and a model
  # reading the list are talking about the same controls.
  #
  # The boxes come from the observation Wrangle just made, never from the model. The picture is for
  # seeing; acting still goes through a ref and every check that comes with it.
  module Annotator
    SOURCE = File.expand_path("macos/annotate.swift", __dir__)

    module_function

    # Writes `output` with a numbered box for each of `boxes` ({ref,x,y,w,h} in image pixels); a box
    # with "mask" => true is filled solid black and labelled "secret N" instead (N is its ref).
    # Boxes that fall outside the image are dropped. Returns the number drawn.
    def annotate(input, output, boxes, size:)
      width, height = size
      drawn = boxes.filter_map { |box| clip(box, width, height) }
      FileUtils.mkdir_p(File.dirname(output))
      stdout, stderr, status = Open3.capture3(*command, input, output, stdin_data: JSON.generate(drawn))
      raise BridgeError, "Could not annotate the screenshot: #{(stderr + stdout).strip[0, 200]}" unless status.success?

      drawn.length
    end

    def colors(input, box, size:)
      area = clip(box, *size, minimum: 1)
      raise ArgumentError, "That area is outside the window" unless area

      command = SwiftTool.command(File.expand_path("macos/colors.swift", __dir__))
      args = area.values_at("x", "y", "w", "h").map { _1.round.to_s }
      output, error, status = Open3.capture3(*command, input, *args)
      raise BridgeError, "Could not sample screenshot colors: #{error.strip[0, 200]}" unless status.success?

      JSON.parse(output)
    end

    # A close-up: `box` (picture pixels) cut out at the picture's own resolution, then enlarged so
    # its long side is at least `long_side` pixels, small print and fine detail included.
    def crop(input, output, box, size:, long_side: 1200)
      box = clip(box, *size)
      raise ArgumentError, "That area is outside the window" unless box

      x, y, w, h = box.values_at("x", "y", "w", "h").map(&:round)
      run_sips("-c", h.to_s, w.to_s, "--cropOffset", y.to_s, x.to_s, input, "--out", output)
      run_sips("-Z", long_side.to_s, output, "--out", output) if [w, h].max < long_side
      { "x" => x, "y" => y, "w" => w, "h" => h }
    end

    def run_sips(*)
      _out, error, status = Open3.capture3("/usr/bin/sips", *)
      raise BridgeError, "Could not crop the screenshot: #{error.strip}" unless status.success?
    end

    def png_size(path)
      header = File.binread(path, 24)
      raise BridgeError, "The screenshot is not a PNG" unless header&.start_with?("\x89PNG".b)

      header[16, 8].unpack("NN")
    end

    def clip(box, width, height, minimum: 2)
      x, y, w, h = box.values_at("x", "y", "w", "h").map(&:to_f)
      x0 = x.clamp(0, width)
      y0 = y.clamp(0, height)
      x1 = (x + w).clamp(0, width)
      y1 = (y + h).clamp(0, height)
      return nil if x1 - x0 < minimum || y1 - y0 < minimum

      clipped = { "ref" => Integer(box["ref"]), "x" => x0, "y" => y0, "w" => x1 - x0, "h" => y1 - y0 }
      box["mask"] ? clipped.merge("mask" => true) : clipped
    end

    def command = SwiftTool.command(SOURCE)
  end
end
