# frozen_string_literal: true

require "test_helper"

# Text read off a screenshot is evidence a reader scans top to bottom. Lines that share a row must
# read as one row, and the refs must follow the order Vision returned them in.
class TextRecognizerTest < Minitest::Test
  def line(text, x, y, h = 18) = { "text" => text, "box" => { "x" => x, "y" => y, "w" => 80, "h" => h } }

  def test_lines_on_one_row_are_joined_and_rows_split
    lines = [line("Name", 10, 100), line("Size", 300, 102), line("draft.txt", 10, 140), line("2 KB", 300, 139)]
    assert_equal "Name   Size\ndraft.txt   2 KB", Wrangle::TextRecognizer.text(lines)
  end

  def test_a_line_half_a_row_away_starts_a_new_row
    assert_equal "milk\neggs", Wrangle::TextRecognizer.text([line("milk", 10, 100), line("eggs", 10, 118)])
  end

  def test_nothing_read_is_empty_text
    assert_equal "", Wrangle::TextRecognizer.text([])
  end

  def test_a_real_screenshot_is_read_with_refs_in_order
    skip "needs Swift" unless File.executable?("/usr/bin/swift")
    image = File.expand_path("fixtures/reach-window.png", __dir__)
    skip "no fixture screenshot" unless File.exist?(image)

    lines = Wrangle::TextRecognizer.lines(image)
    assert_equal "v1", lines.first["ref"]
    assert(lines.any? { |entry| entry["text"].include?("Shadow text here") })
  end
end
