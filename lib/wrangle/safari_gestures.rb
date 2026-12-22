# frozen_string_literal: true

require "open3"
require "securerandom"
require_relative "swift_tool"

module Wrangle
  # Pointer feedback and gestures that need coordination outside the page.
  module SafariGestures
    private

    def validate_scroll_amount!(kind, amount)
      raise ArgumentError, "--amount requires a scroll" unless kind == "scroll"
      return if amount.is_a?(Numeric) && amount.real? && amount.finite? && amount.between?(0.1, 5)

      raise ArgumentError, "--amount must be a number from 0.1 to 5 screens"
    end

    def dispatch_action(observed, text, select_range, direction, amount)
      return drag(observed, direction || "left") if observed["kind"] == "drag"

      show_pointer(observed, text) unless select_range
      nonce = SecureRandom.hex(8)
      request = act_request(observed, nonce, text)
      request["amount"] = amount.to_f if amount
      request["range"] = select_range.split(":").map(&:to_i) if select_range

      result = deliver(request, nonce)
      wait_for_scroll(amount) if request["smooth"] && result["status"] == "executed"
      result
    end

    def show_pointer(observed, text)
      Pointer.show_web(observed, text) do |op|
        page_request({ "op" => op, "node" => observed["node"] })
      end
    end

    def drag(observed, direction)
      raise ArgumentError, "Drag requires WRANGLE_DRAG=1" unless ENV["WRANGLE_DRAG"] == "1"
      raise ArgumentError, "Invalid drag direction" unless %w[left right up down].include?(direction)

      # Compile before locating: the frame may move during a cold build.
      command = ENV["WRANGLE_DRAG_COMMAND"] || SwiftTool.command(File.join(__dir__, "macos/drag.swift"))
      point = page_request({ "op" => "locate", "node" => observed.fetch("node"), "drag" => true })
      raise StalePage, "Something else is over the frame" unless point["status"] == "ok"

      coords = drag_coordinates(point, direction)
      Pointer.overlay_glide(*coords.first(2))
      Pointer.signal("move #{coords[2]} #{coords[3]} 500")
      _, _, status = Open3.capture3(*command, *coords.map(&:to_s))
      raise StalePage, "Something else is over the frame" unless status.success?

      { "status" => "executed" }
    end

    def drag_coordinates(point, direction)
      x, y, w, h = point.values_at("x", "y", "w", "h")
      dx = { "left" => -w, "right" => w }.fetch(direction, 0) / 3.0
      dy = { "up" => -h, "down" => h }.fetch(direction, 0) / 3.0
      [x, y, x + dx, y + dy].map(&:round)
    end

    def scroll_timeout(amount)
      (0.6 + (0.4 * (amount || 0.5))).clamp(1.2, 3.0)
    end

    def wait_for_scroll(amount)
      deadline = now + scroll_timeout(amount)
      previous = nil
      while now < deadline
        pause(0.05)
        y = page_request({ "op" => "scroll_y" })["y"]
        break if y.nil? || y == previous

        previous = y
      end
    end
  end
end
