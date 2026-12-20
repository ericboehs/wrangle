# frozen_string_literal: true

require "json"
require "open3"

require_relative "errors"
require_relative "swift_tool"

module Wrangle
  # The text in a window, read off its screenshot by Apple's on-device Vision framework.
  #
  # Accessibility trees miss text that apps draw themselves or bury in web views: Slack's message
  # list, a Finder status bar, a canvas. Reading the pixels fills that in. It is evidence for reading,
  # not a way to act: nothing here is a target, and every line says where it came from.
  module TextRecognizer
    SOURCE = File.expand_path("macos/ocr.swift", __dir__)
    MAX_LINES = 2000

    module_function

    # Lines in reading order, each { "ref" => "v1", "text", "confidence", "box" => {x,y,w,h} } in
    # image pixels. `min_confidence` drops lines Vision itself doubts.
    def lines(image, min_confidence: 0.3)
      stdout, stderr, status = Open3.capture3(*SwiftTool.command(SOURCE), image)
      raise BridgeError, "Text recognition failed: #{stderr.strip[0, 200]}" unless status.success?

      raw = JSON.parse(stdout)
      raise BridgeError, "Text recognition returned no list" unless raw.is_a?(Array)

      kept = raw.select { |line| line["confidence"].to_f >= min_confidence }.first(MAX_LINES)
      kept.each_with_index.map do |line, index|
        { "ref" => "v#{index + 1}", "text" => line["text"].to_s, "confidence" => line["confidence"],
          "box" => line.slice("x", "y", "w", "h") }
      end
    rescue JSON::ParserError
      raise BridgeError, "Text recognition returned unreadable output"
    end

    # The lines joined as a reader would see them: one per row, words on a row separated by a gap.
    def text(lines)
      rows = []
      lines.each do |line|
        box = line["box"]
        middle = box["y"] + (box["h"] / 2.0)
        row = rows.last
        if row && (middle - row[:middle]).abs <= [4, box["h"] / 2.0].max
          row[:parts] << line["text"]
        else
          rows << { middle:, parts: [line["text"]] }
        end
      end
      rows.map { |row| row[:parts].join("   ") }.join("\n")
    end
  end
end
