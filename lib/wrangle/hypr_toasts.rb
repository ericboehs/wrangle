# frozen_string_literal: true

require_relative "hypr_layers"

module Wrangle
  # Omarchy's notification layer takes clicks in the whole box around its toasts, the empty part beside a narrow one
  # included (its input region, in notifications/Service.qml). That box is not to be had from the desktop, so it is
  # worked out from where the screen differs from the windows' own pictures.
  class HyprToasts
    LAYER = "omarchy-notifications"
    # Only every fourth row of pixels is compared: a toast is far higher, and its sides cross each row.
    ROWS = 4
    # The bar and the gaps around windows, which have no picture of their own, are thinner than this.
    EDGE = 24
    # A window's rounded corners differ from its own picture without anything over them. Smaller than any toast.
    CORNER = 24

    # front: the window to click in; beside: the others that show.
    def initialize(layer, front, beside)
      @box = layer.values_at("x", "y", "w", "h")
      @front = front
      @beside = beside.select { part(_1) }
    end

    # Whether a click in area [x, y, w, h] misses the toasts. pictures: a window's own picture and the screen where
    # it is, or nil. A toast that lies on other windows too, or could lie where no window is, shows only part of the
    # box, so any one then covers the whole layer.
    def clear?(area, pictures)
      return false unless known?

      drawn = differing(@front, pictures[@front])
      return !near?(area, drawn) if @beside.empty?

      drawn.nil? && @beside.all? { |window| pictures[window] && differing(window, pictures[window]).nil? }
    end

    private

    # Whether windows lie under all of the layer but its edges.
    def known?
      x, y, width, height = @box
      rects = [@front, *@beside].map { rect(_1) }
      inner(x, width).all? do |column|
        inner(y, height).all? do |row|
          rects.any? do |left, top, wide, high|
            column.between?(left - EDGE, left + wide + EDGE) && row.between?(top - EDGE, top + high + EDGE)
          end
        end
      end
    end

    def inner(start, size) = ((start + (2 * EDGE))..(start + size - (2 * EDGE))).step(EDGE)

    def near?(area, drawn)
      drawn && [0, 1].all? do |at|
        area[at] < drawn[at + 2] + HyprLayers::NEAR && drawn[at] < area[at] + area[at + 2] + HyprLayers::NEAR
      end
    end

    # The box [left, top, right, bottom] of the desktop around all that differs in the layer's part of a window; all
    # of that part when the pictures cannot be compared.
    def differing(window, (alone, shown))
      left, top, right, bottom = place = part(window)
      return place if place.nil? || alone[0, 2] != shown[0, 2]

      scale = [0, 1].map { shown[_1].fdiv(window["size"][_1]) }
      columns = pixels(window, 0, left, right, scale)
      skipped = skipped(window, scale)
      found = pixels(window, 1, top, bottom, scale).step(ROWS).filter_map do |row|
        ends = apart(alone, shown, row, columns, skipped.filter_map { |across, down| across if down.cover?(row) })
        [row, *ends] if ends
      end
      on_desktop(window, found, scale) unless found.empty?
    end

    def on_desktop(window, found, scale)
      x, y = window["at"]
      rows, lefts, rights = found.transpose
      [x + (lefts.min / scale[0]), y + (rows.first / scale[1]),
       x + ((rights.max + 1) / scale[0]), y + ((rows.last + ROWS) / scale[1])]
    end

    # The first and last of columns where the pictures differ in a row, but for the skipped ranges.
    def apart(alone, shown, row, columns, skipped)
      one, other = [alone, shown].map { HyprLayers.pixels(_1, row, columns) }
      return if one == other

      pairs = one.bytes.zip(other.bytes)
      differs = lambda do |at|
        (pairs[at][0] - pairs[at][1]).abs > HyprLayers::FAINT && skipped.none? { _1.cover?(columns.begin + (at / 3)) }
      end
      first = pairs.each_index.find(&differs) or return
      [first, (pairs.length - 1).downto(first).find(&differs)].map { columns.begin + (_1 / 3) }
    end

    # What need not match a window's own picture, as ranges of its columns and rows: its corners, and the windows
    # drawn over it, which are compared with their own pictures instead.
    def skipped(window, scale)
      x, y, width, height = rect(window)
      corners = [x, x + width - CORNER].product([y, y + height - CORNER]).map { [*_1, CORNER, CORNER] }
      over = [@front, *@beside].select { over?(_1, window) }.map { rect(_1) }
      [*corners, *over].map do |left, top, wide, high|
        [pixels(window, 0, left, left + wide, scale), pixels(window, 1, top, top + high, scale)]
      end
    end

    def over?(other, window)
      other["address"] != window["address"] && other["floating"] && (!window["floating"] || other.equal?(@front))
    end

    # The part of a window under the layer, [left, top, right, bottom], or nil.
    def part(window)
      x, y, width, height = rect(window)
      left, top = [x, y].zip(@box).map(&:max)
      right, bottom = [x + width, y + height].zip([@box[0] + @box[2], @box[1] + @box[3]]).map(&:min)
      [left, top, right, bottom] if left < right && top < bottom
    end

    def rect(window) = [*window["at"], *window["size"]]

    # Desktop places from..to along axis as the pixels of the window's picture.
    def pixels(window, axis, from, to, scale)
      limit = (window["size"][axis] * scale[axis]).round
      first, last = [((from - window["at"][axis]) * scale[axis]).floor, ((to - window["at"][axis]) * scale[axis]).ceil]
                    .map { _1.clamp(0, limit) }
      first...last
    end
  end
end
