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
    @run = Wrangle::AgentRun.new(said: "where", pins: [%w[Notes com.apple.Notes]])
    @calls = []
    @found = { "Save" => { "x" => -1300, "y" => 40, "w" => 30, "h" => 14, "count" => 1 },
               "Font" => { "x" => -1000, "y" => 100, "w" => 28, "h" => 14, "count" => 3 } }
  end

  def draw(request, status: 0)
    guard = -> { Wrangle::AgentGuard.new(front: %w[Notes com.apple.Notes], run: @run) }
    tool = Wrangle::AgentDraw.new(run: @run, guard:, mac: lambda { |args|
      @calls << args
      queries = JSON.parse(args[args.index("--locate") + 1])
      report = { display: [-1440, 0, 1440, 900], found: queries.map { @found[_1] },
                 lines: [[-1300, 40, 30, 14], [-1300, 60, "x", 14], [-1000, 100, 28, 14]] }
      next ["", "the screen is locked\n", Status.new(status)] unless status.zero?

      ["#{JSON.generate(report)}\n", "", Status.new(0)]
    })
    result = nil
    out, err = capture_io { result = tool.run(JSON.generate(request)) }
    [result, out, err]
  end

  def drawing = @run.drawing["marks"]

  DISPLAY = [-1440, 0, 1440, 900].freeze

  def test_text_is_located_in_the_pinned_app_and_said_back
    result, out, = draw({ marks: [{ shape: "circle", text: "Save", label: "here" }, { shape: "arrow", text: "Font" }] })
    assert_equal 0, result
    assert_equal ["this-mac", "--app", "Notes", "--require-front", *Wrangle::AgentDialogs.owners, "--locate",
                  '["Save","Font"]'], @calls.first
    circle = { "shape" => "circle", "x" => -1300, "y" => 40, "w" => 30, "h" => 14, "label" => "here", "count" => 1 }
    arrow = { "shape" => "arrow", "x" => -1000, "y" => 100, "w" => 28, "h" => 14, "label" => "", "count" => 3 }
    assert_equal [circle, arrow], drawing
    assert_match(/Asked the app to draw a circle on “Save” labelled “here”/, out)
    # The other text on the screen goes too, for the app to keep labels off it.
    assert_equal [[-1300, 40, 30, 14], [-1000, 100, 28, 14]],
                 @run.drawing["avoid"]
    assert_match(/3 places read so; the first is marked/, out)
    assert_match(/Do not click for them/, out)
  end

  # The picture the model saw is 1400 pixels wide for 1440 points; a point alone marks a small spot around it.
  # With a size x and y are the top-left corner, alone they are the middle.
  def test_a_point_of_the_picture_maps_to_screen_points
    result, = draw({ image: [1400, 875], display: DISPLAY,
                     marks: [{ shape: "box", x: 630, y: 420, w: 140, h: 35 },
                             { shape: "label", x: 700, y: 437.5, label: "2" }] })
    assert_equal 0, result
    box, label = drawing
    assert_equal [-792.0, 432.0, 144.0, 36.0], box.values_at("x", "y", "w", "h")
    assert_equal [-738.0, 432.0, 36.0, 36.0], label.values_at("x", "y", "w", "h")
  end

  def test_a_cropped_window_still_maps_to_the_same_display
    request = { image: [1280, 800], display: DISPLAY, crop: [-1200, 100, 640, 400],
                marks: [{ shape: "box", x: 600, y: 380, w: 80, h: 40 }] }
    assert_equal 0, draw(request).first
    assert_equal [-900, 290, 40, 20], drawing.first.values_at("x", "y", "w", "h")
    assert_equal 1, draw(request.merge(crop: [-500, 100, 640, 400])).first
  end

  # Eric's note in Notes: the box sat half its size up and to the left, over the sidebar.
  def test_a_box_goes_round_what_the_agent_measured
    marks = [{ shape: "box", x: 350, y: 618, w: 204, h: 68 }, { shape: "circle", x: 350, y: 618, w: 204 }]
    assert_equal 0, draw({ image: [1440, 900], display: DISPLAY, marks: }).first
    assert_equal [-1090, 618, 204, 68], drawing[0].values_at("x", "y", "w", "h")
    assert_equal [-1108, 600, 36, 36], drawing[1].values_at("x", "y", "w", "h")
  end

  def test_what_cannot_be_drawn_is_said_and_nothing_else_is_drawn
    result, out, = draw({ image: [1400, 875], display: DISPLAY,
                          marks: [{ shape: "circle", text: "Nope" }, { shape: "fill", x: 1, y: 1 },
                                  { shape: "box", x: 0, y: 0, w: 1400, h: 875 }, { shape: "arrow", x: 5000, y: 1 },
                                  { shape: "circle", x: 3 }] })
    assert_equal 1, result
    assert_nil @run.drawing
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
    tool = Wrangle::AgentDraw.new(run: @run, guard: -> {}, mac: ->(_) {})
    _, err = capture_io { assert_equal 2, tool.run("{nope") }
    assert_match(/not JSON/, err)
  end

  # Marks by point are refused when the app is now on another display than the picture showed.
  def test_a_point_needs_the_display_of_the_last_picture
    [nil, [0, 0, 1440, 900]].each do |display|
      result, out, = draw({ image: [1400, 875], display:, marks: [{ shape: "box", x: 700, y: 400 }] })
      assert_equal 1, result
      assert_match(/another display than in the last picture; look again/, out)
    end
  end

  # A label cannot relabel a control: a step number, or a few plain words with nothing risky; else none.
  def test_labels_are_a_step_number_or_a_few_plain_words
    assert_equal "1", Wrangle::AgentDraw.label(" 1 ")
    assert_equal "12", Wrangle::AgentDraw.label("12")
    assert_equal "Font menu", Wrangle::AgentDraw.label(" Font\t\nmenu ")
    assert_equal "Réglages, puis 2.", Wrangle::AgentDraw.label("Réglages, puis 2.")
    ["1 \u202Eevil", "x" * 25, "Delete", "click OK", "Sign out", "☠ here", "here →", "a\u200Bb", "", nil]
      .each { assert_equal "", Wrangle::AgentDraw.label(_1), _1.inspect }
  end

  def test_a_label_mark_needs_a_label_that_may_be_shown
    result, out, = draw({ marks: [{ shape: "label", text: "Save", label: "Delete" },
                                  { shape: "circle", text: "Save", label: "Pay here" }] })
    assert_equal 0, result
    assert_match(/a label is a step number or a few plain words/, out)
    assert_match(/its label was left off/, out)
    assert_equal([""], drawing.map { _1["label"] })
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
