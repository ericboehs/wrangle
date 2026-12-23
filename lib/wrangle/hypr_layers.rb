# frozen_string_literal: true

module Wrangle
  # Layer surfaces (bar, dock, notifications, launcher) over a place on a Hyprland desktop. Hyprland says where each
  # one is, not what it draws or which clicks it takes, so any of them over a place covers it, except two of
  # Omarchy's that are far larger than what they show and let clicks through elsewhere (their input region, in
  # DockWindow.qml and notifications/Service.qml of the Omarchy shell). Those cover it where the screen differs
  # from the window's own picture.
  module HyprLayers
    SPARSE = %w[omarchy-dock omarchy-notifications].freeze
    # How far around the place, in layout pixels, nothing may be drawn either: they also take clicks in the gaps
    # between two toasts (8) and between the dock's icons (12, or 60 around an icon that has no picture).
    NEAR = 48
    # An auto-hidden dock takes the pointer in an invisible strip (5 pixels) along its screen edge.
    STRIP = 16
    # A window may be drawn slightly see-through (0.985 on Omarchy), which changes a colour by up to 4 of 255.
    FAINT = 8

    module_function

    # The first of layers that surely takes a click in area [x, y, w, h].
    def solid(layers, area, screens) = layers.find { |layer| !sparse?(layer) || strip?(layer, area, screens) }

    def sparse?(layer) = SPARSE.include?(layer["namespace"])

    # Along the dock's long side that is nearer to the edge of its screen. screens: [[x, y], [width, height]] each.
    def strip?(layer, area, screens)
      return false unless layer["namespace"] == "omarchy-dock"

      at = layer["w"] >= layer["h"] ? 1 : 0
      start = layer.values_at("x", "y")[at]
      size = layer.values_at("w", "h")[at]
      return area[at] + area[at + 2] > start + size - STRIP if far?(start + (size / 2.0), at, screens)

      area[at] < start + STRIP
    end

    # Past the middle of its screen, along axis.
    def far?(middle, axis, screens)
      screens.any? do |from, length|
        middle.between?(from[axis], from[axis] + length[axis]) && middle > from[axis] + (length[axis] / 2.0)
      end
    end

    # Whether the screen shows just the window around area: alone is the window's own picture, shown the screen
    # where it is, both [width, height, bytes].
    def bare?(window, area, alone, shown)
      return false unless alone[0, 2] == shown[0, 2]

      columns, rows = [0, 1].map do |at|
        span(area[at] - window["at"][at], area[at + 2], shown[at].fdiv(window["size"][at]), shown[at])
      end
      return false if columns.none? || rows.none?

      rows.all? { |row| alike?(*[alone, shown].map { |picture| pixels(picture, row, columns) }) }
    end

    def pixels((width, _, bytes), row, columns)
      bytes.byteslice(((row * width) + columns.begin) * 3, columns.size * 3)
    end

    def alike?(one, other)
      one == other || one.bytes.zip(other.bytes).all? { |a, b| b && (a - b).abs <= FAINT }
    end

    def span(start, size, scale, limit)
      from, to = [((start - NEAR) * scale).floor, ((start + size + NEAR) * scale).ceil].map { _1.clamp(0, limit) }
      from...to
    end
  end
end
