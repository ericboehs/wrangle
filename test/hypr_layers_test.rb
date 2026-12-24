# frozen_string_literal: true

require "test_helper"

# What Omarchy's dock and notification layers cover, on made-up pictures of a 1920x1080 desktop.
class HyprLayersTest < Minitest::Test
  LAYER = { "namespace" => "omarchy-notifications", "x" => 1320, "y" => 0, "w" => 600, "h" => 1080 }.freeze
  # A 560 wide toast above two of 160, all against the right edge.
  WIDE = [1340, 36, 560, 58].freeze
  NARROW = [[1740, 106, 160, 58], [1740, 176, 160, 58]].freeze

  def window(address, *place, **more)
    { "address" => address, "at" => place[0, 2], "size" => place[2, 2], "floating" => false }
      .merge(more.transform_keys(&:to_s))
  end

  # A window's own picture, and the screen where it is with boxes (of the desktop) drawn over it.
  def pictures(window, boxes, scale: 1)
    x, y = window["at"]
    width, height = window["size"].map { _1 * scale }
    plain = "\x20".b * (width * 3)
    shown = (0...height).map do |row|
      line = plain.dup
      boxes.each do |left, top, wide, high|
        next unless (((top - y) * scale)...((top - y + high) * scale)).cover?(row)

        from, to = [left - x, left - x + wide].map { (_1 * scale).clamp(0, width) }
        line[from * 3, (to - from) * 3] = "\xc0".b * ((to - from) * 3)
      end
      line
    end
    [[width, height, plain * height], [width, height, shown.join]]
  end

  def clear?(area, boxes, front, *beside, scale: 1)
    seen = [front, *beside].to_h { [_1, pictures(_1, boxes, scale:)] }
    Wrangle::HyprToasts.new(LAYER, front, beside).clear?(area, seen)
  end

  def test_the_empty_part_beside_a_narrow_toast_is_covered
    front = window("0x1", 12, 38, 1896, 1030)
    [1, 2].each do |scale|
      refute clear?([1420, 160, 60, 22], [WIDE, *NARROW], front, scale:), "in the box around all three"
      refute clear?([1420, 260, 60, 22], [WIDE, *NARROW], front, scale:), "just under that box"
      assert clear?([1420, 300, 60, 22], [WIDE, *NARROW], front, scale:), "well under it"
      assert clear?([1420, 160, 60, 22], NARROW, front, scale:), "the box is only as wide as the widest"
      assert clear?([1420, 160, 60, 22], [], front, scale:)
    end
  end

  def test_over_other_windows_too_any_toast_covers_the_whole_layer
    top = window("0x1", 12, 38, 1896, 500)
    bottom = window("0x2", 12, 552, 1896, 516)
    area = [1420, 900, 60, 22]
    assert clear?(area, [], bottom, top)
    refute clear?(area, [WIDE], bottom, top), "only the other window shows it"
    refute clear?(area, [[1740, 600, 160, 58]], bottom, top)

    seen = { bottom => pictures(bottom, []), top => nil }
    refute Wrangle::HyprToasts.new(LAYER, bottom, [top]).clear?(area, seen), "no picture proves nothing"
  end

  def test_a_window_over_another_is_compared_with_its_own_picture
    tiled = window("0x1", 12, 38, 1896, 1030)
    dialog = window("0x2", 1000, 300, 600, 400, floating: true)
    seen = { tiled => pictures(tiled, [[1000, 300, 600, 400]]), dialog => pictures(dialog, []) }
    area = [1420, 500, 60, 22]
    assert Wrangle::HyprToasts.new(LAYER, dialog, [tiled]).clear?(area, seen)
    assert Wrangle::HyprToasts.new(LAYER, tiled, [dialog]).clear?([1420, 800, 60, 22], seen)
    seen[dialog] = pictures(dialog, [[1440, 310, 160, 58]])
    refute Wrangle::HyprToasts.new(LAYER, dialog, [tiled]).clear?(area, seen)
  end

  def test_over_the_bare_desktop_a_toast_cannot_be_ruled_out
    refute clear?([1420, 500, 60, 22], [], window("0x1", 1000, 300, 600, 400))
  end

  def test_rounded_corners_are_no_toast_and_pictures_of_other_sizes_prove_nothing
    front = window("0x1", 12, 38, 1896, 1030)
    area = [1420, 500, 60, 22]
    assert clear?(area, [[1896, 38, 12, 12], [1896, 1056, 12, 12]], front)

    alone, = pictures(front, [])
    seen = { front => [alone, [1, 1, "abc"]] }
    refute Wrangle::HyprToasts.new(LAYER, front, []).clear?(area, seen)
  end

  def test_pictures_of_other_lengths_are_never_alike
    refute Wrangle::HyprLayers.alike?("".b, "\xff\xff\xff".b)
    refute Wrangle::HyprLayers.alike?("\xff".b, "\xff\0\0".b)
    refute Wrangle::HyprLayers.alike?("\xff\0\0".b, "\xff".b)
    assert Wrangle::HyprLayers.alike?("\x08\0\0".b, "\0\0\0".b)
  end

  # B, with a dock along its top, right of A, which reaches higher up.
  def test_a_hidden_dock_is_judged_by_its_own_monitor
    dock = { "namespace" => "omarchy-dock", "monitor" => "B", "x" => 2560, "y" => 0, "w" => 1920, "h" => 207 }
    screens = { "A" => [[0, -800], [2560, 1440]], "B" => [[2560, 0], [1920, 1080]] }
    strip = ->(layer, area) { Wrangle::HyprLayers.strip?(layer, area, screens) }

    assert strip.call(dock, [3000, 1, 40, 8])
    refute strip.call(dock, [3000, 150, 40, 8])
    bottom = dock.merge("y" => 873)
    assert strip.call(bottom, [3000, 1070, 40, 8])
    refute strip.call(bottom, [3000, 880, 40, 8])
    assert strip.call(dock.merge("monitor" => "gone"), [3000, 150, 40, 8]), "an unknown monitor proves nothing"
  end
end
