# frozen_string_literal: true

require_relative "errors"

module Wrangle
  # Reading grim's pictures, and comparing them.
  module HyprPictures
    # A PPM from grim: [width, height, bytes]. One cut short proves nothing about what is on the screen.
    def ppm(data)
      data = data.b
      head = data.match(/\AP6\s+(\d+)\s+(\d+)\s+\d+\s/n) or raise DriverUnavailable, "grim gave no PPM picture"
      width, height = head.captures.map { Integer(_1, 10) }
      bytes = data.byteslice(head.end(0)..)
      raise DriverUnavailable, "grim gave an incomplete picture" unless bytes.bytesize == width * height * 3

      [width, height, bytes]
    end

    # The very same bytes in box [x, y, w, h] of two details of the same size.
    def same_within?(before, after, box)
      return false unless before && after && before[0, 2] == after[0, 2]

      width, height = before
      left = box[0].clamp(0, width)
      top = box[1].clamp(0, height)
      right = (box[0] + box[2]).clamp(left, width)
      bottom = (box[1] + box[3]).clamp(top, height)
      (top...bottom).all? do |row|
        at = ((row * width) + left) * 3
        before[2].byteslice(at, (right - left) * 3) == after[2].byteslice(at, (right - left) * 3)
      end
    end

    # More than a blinking cursor.
    def same?(before, after)
      return false unless before && after && before.length == after.length

      before.zip(after).count { |a, b| (a - b).abs > 8 } * 200 <= before.length
    end
  end
end
