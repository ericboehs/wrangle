# frozen_string_literal: true

require "test_helper"

# The agent's marks, placed on text the Mac tool finds or on a point of its last picture. No Mac: the Mac tool is a
# stand-in that reports a Retina display of 1440x900 points whose left edge is at -1440.
class AgentDrawTest < Minitest::Test
  Status = Struct.new(:exitstatus) do
    def success? = exitstatus.zero?
  end

  def setup
    super
    @dir = Dir.mktmpdir
    @pins = File.join(@dir, "pins")
    Wrangle::AgentGuard.pin(@pins, "Notes", "com.apple.Notes")
    @calls = []
    @found = { "Save" => { "x" => -1300, "y" => 40, "w" => 30, "h" => 14, "count" => 1 },
               "Font" => { "x" => -1000, "y" => 100, "w" => 28, "h" => 14, "count" => 3 } }
  end

  def teardown
    FileUtils.remove_entry(@dir)
    super
  end

  def draw(request, status: 0)
    guard = -> { Wrangle::AgentGuard.new(front: %w[Notes com.apple.Notes], spoken: "where", pins: @pins) }
    tool = Wrangle::AgentDraw.new(dir: @dir, guard:, mac: lambda { |args|
      @calls << args
      queries = JSON.parse(args[args.index("--locate") + 1])
      report = { display: [-1440, 0, 1440, 900], found: queries.map { @found[_1] } }
      next ["", "the screen is locked\n", Status.new(status)] unless status.zero?

      ["#{JSON.generate(report)}\n", "", Status.new(0)]
    })
    result = nil
    out, err = capture_io { result = tool.run(JSON.generate(request)) }
    [result, out, err]
  end

  def drawing = JSON.parse(File.read(File.join(@dir, "drawing.json")))

  def test_text_is_located_in_the_pinned_app_and_said_back
    result, out, = draw({ marks: [{ shape: "circle", text: "Save", label: "here" }, { shape: "arrow", text: "Font" }] })
    assert_equal 0, result
    assert_equal ["this-mac", "--app", "Notes", "--require-front", "--locate", '["Save","Font"]'], @calls.first
    circle = { "shape" => "circle", "x" => -1300, "y" => 40, "w" => 30, "h" => 14, "label" => "here", "count" => 1 }
    arrow = { "shape" => "arrow", "x" => -1000, "y" => 100, "w" => 28, "h" => 14, "label" => "", "count" => 3 }
    assert_equal [circle, arrow], drawing
    assert_match(/circle on “Save” labelled “here”/, out)
    assert_match(/3 places read so; the first is marked/, out)
    assert_match(/Do not click for them/, out)
  end

  # The picture the model saw is 1400 pixels wide for 1440 points; a point alone marks a small spot around it.
  def test_a_point_of_the_picture_maps_to_screen_points
    result, = draw({ image: [1400, 875], marks: [{ shape: "box", x: 700, y: 437.5, w: 140, h: 35 },
                                                 { shape: "label", x: 700, y: 437.5, label: "2" }] })
    assert_equal 0, result
    box, label = drawing
    assert_equal [-720.0, 450.0, 144.0, 36.0], box.values_at("x", "y", "w", "h")
    assert_equal [-738.0, 432.0, 36.0, 36.0], label.values_at("x", "y", "w", "h")
  end

  def test_what_cannot_be_drawn_is_said_and_nothing_else_is_drawn
    result, out, = draw({ image: [1400, 875],
                          marks: [{ shape: "circle", text: "Nope" }, { shape: "fill", x: 1, y: 1 },
                                  { shape: "box", x: 0, y: 0, w: 1400, h: 875 }, { shape: "arrow", x: 5000, y: 1 },
                                  { shape: "circle", x: 3 }] })
    assert_equal 1, result
    refute_path_exists File.join(@dir, "drawing.json")
    assert_match(/“Nope” is not on the screen/, out)
    assert_match(/shape must be one of/, out)
    assert_match(/mark one control, not an area/, out)
    assert_match(/outside the picture/, out)
    assert_match(/give text, or x and y/, out)
    assert_match(/Nothing was drawn/, out)
  end

  def test_no_picture_yet_for_a_point
    _, out, = draw({ marks: [{ shape: "circle", x: 3, y: 4 }] })
    assert_match(/look first/, out)
  end

  def test_refusals
    assert_equal 2, draw({ marks: [] })[0]
    assert_equal 2, draw({ marks: Array.new(6) { { shape: "circle", text: "Save" } } })[0]
    assert_equal 2, draw({ marks: ["circle"] })[0]
    result, _, err = draw({ marks: [{ shape: "circle", text: "Save" }] }, status: 1)
    assert_equal 2, result
    assert_match(/cannot see the screen: the screen is locked/, err)
    tool = Wrangle::AgentDraw.new(dir: @dir, guard: -> {}, mac: ->(_) {})
    _, err = capture_io { assert_equal 2, tool.run("{nope") }
    assert_match(/not JSON/, err)
  end

  # A label is one short line: no control or direction characters, at most 32 characters.
  def test_labels_are_short_and_visible
    assert_equal "1 \\u{202E}evil line", Wrangle::AgentDraw.label(" 1 \u202Eevil\t\nline ")
    long = Wrangle::AgentDraw.label("x" * 50)
    assert_equal 32, long.length
    assert long.end_with?("…")
    assert_equal "", Wrangle::AgentDraw.label(nil)
  end

  def test_clean_keeps_only_well_formed_marks
    marks = [{ "shape" => "circle", "x" => 1, "y" => 2, "w" => 3, "h" => 4, "label" => "a" },
             { "shape" => "box", "x" => Float::NAN, "y" => 2, "w" => 3, "h" => 4 },
             { "shape" => "box", "x" => "1", "y" => 2, "w" => 3, "h" => 4 }, "x"] +
            Array.new(6) { { "shape" => "label", "x" => 1, "y" => 1, "w" => 1, "h" => 1 } }
    cleaned = Wrangle::AgentDraw.clean(marks)
    assert_equal 2, cleaned.size
    assert_equal({ "shape" => "circle", "x" => 1, "y" => 2, "w" => 3, "h" => 4, "label" => "a" }, cleaned[0])
    assert_empty Wrangle::AgentDraw.clean("x")
  end
end
