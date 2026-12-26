# frozen_string_literal: true

require "json"
require "open3"

module Wrangle
  # `wrangle agent-tool draw JSON`: the agent shows the user where something is, with a circle, box, arrow or short
  # label the voice app draws over the screen. It sends no input, so nothing is asked. Each mark sits on text the
  # Mac tool finds on the screen, or on a point of the last picture the agent saw (its own pixels, mapped to screen
  # points). The marks go to `wrangle agent` (AgentRun); it passes them to the app, which draws them below its panel
  # and never over it.
  class AgentDraw
    SHAPES = %w[circle box arrow label].freeze
    MARKS = 5
    # A step number, or a few plain words: no symbols, nothing risky, so it cannot relabel a control.
    LABEL = 24
    STEP = /\A\d{1,2}\z/
    WORDS = /\A[\p{L}\p{N}](?:[\p{L}\p{N} .,:'’-]*[\p{L}\p{N}.])?\z/
    # Words a click no longer asks for by itself (OK, Sign out, Paste…) still may not be a label: it could relabel one.
    RELABEL = /\b(?:ok|okay|yes|continue|confirm|accept|agree|approve|proceed|sign\s+out|log\s*out|share|clear|
                archive|leave|replace|comment|commit|push|run|execute|follow|like|paste|auto-?fill)\b/ix
    # Text lines on the screen that a label keeps off, in screen points.
    LINES = 400
    TEXT = 80
    # Points: an outline as big as a window could pass for a frame of the app's own.
    LARGEST = [480, 320].freeze
    # A point of the picture marks a box this size around it.
    SPOT = 36

    def initialize(run: AgentRun.received, guard: -> { AgentGuard.new },
                   mac: ->(args) { Open3.capture3(VncTool.binary, *args) })
      @run = run
      @guard = guard
      @mac = mac
    end

    # Only in a run for the voice app, which alone can show a drawing.
    def self.tool(argv)
      return 2 unless argv.size == 2 && ENV["WRANGLE_AGENT_DRAWS"] == "1"

      new.run(argv[1])
    end

    def run(json)
      request = parse(json)
      marks = request.fetch("marks")
      display, found, lines = locate(marks.filter_map { _1["text"] })
      placed = marks.map { |mark| place(mark, display, request, found) }
      drawn = placed.grep(Hash)
      puts(placed.zip(marks).map { |result, mark| result.is_a?(Hash) ? said(result, mark) : result })
      return puts("Nothing was drawn.") || 1 if drawn.empty?

      @run.draw(drawn, lines)
      puts("The app shows what fits clear of its panel and of other text, for a few seconds; it may leave some " \
           "out. Do not click for them; say in a few words what to do.")
      0
    rescue AgentGuard::Refused => e
      warn e.message
      2
    end

    # What `wrangle agent` sends the app: only well-formed marks, at most MARKS, labels short and visible.
    def self.clean(marks)
      return [] unless marks.is_a?(Array)

      marks.first(MARKS).filter_map do |mark|
        next unless mark.is_a?(Hash) && SHAPES.include?(mark["shape"])

        box = mark.values_at("x", "y", "w", "h")
        next unless box.all? { _1.is_a?(Numeric) && _1.to_f.finite? } && box[2].between?(1, LARGEST[0]) &&
                    box[3].between?(1, LARGEST[1])

        { "shape" => mark["shape"], "x" => box[0].round(1), "y" => box[1].round(1), "w" => box[2].round(1),
          "h" => box[3].round(1), "label" => label(mark["label"]) }
      end
    end

    # Boxes of text on the screen, as `wrangle agent` sends them: at most LINES, each four finite numbers.
    def self.boxes(list)
      return [] unless list.is_a?(Array)

      list.first(LINES).select do |box|
        box.is_a?(Array) && box.size == 4 && box.all? { _1.is_a?(Numeric) && _1.to_f.finite? }
      end
    end

    # A step number, or up to LABEL letters, digits and plain punctuation with no risky word; otherwise none.
    def self.label(text)
      words = text.to_s.gsub(/[[:space:]]+/, " ").strip
      return words if words.match?(STEP)
      if words.length > LABEL || !words.match?(WORDS) || words.match?(/#{AgentGuard::RISK}/io) || words.match?(RELABEL)
        return ""
      end

      words
    end

    private

    def parse(json)
      # With no language set, as in an app that `open` started, these arrive marked as plain ASCII.
      request = JSON.parse(json.dup.force_encoding(Encoding::UTF_8).scrub)
      marks = request.is_a?(Hash) && request["marks"]
      refuse("give 1 to #{MARKS} marks") unless marks.is_a?(Array) && marks.size.between?(1, MARKS)
      marks.each { |mark| refuse("each mark is an object with a shape") unless mark.is_a?(Hash) }
      request
    rescue JSON::ParserError
      refuse("the marks are not JSON")
    end

    # Where each text is, in screen points, and the display in points; nothing is located when no mark has text.
    def locate(texts)
      texts = texts.grep(String).map(&:strip).select { _1.length.between?(1, TEXT) }.uniq.first(8)
      report = JSON.parse(utf8(mac(["--locate", JSON.generate(texts)])).lines.last.to_s)
      [report.fetch("display"), texts.zip(report.fetch("found")).to_h, self.class.boxes(report["lines"])]
    rescue JSON::ParserError, KeyError
      refuse("cannot see the screen")
    end

    def mac(args)
      out, err, status = @mac.call(@guard.call.look + args)
      refuse("cannot see the screen: #{err.to_s.strip.lines.last&.strip}") unless status.success?
      out
    end

    def utf8(text) = text.dup.force_encoding(Encoding::UTF_8).scrub

    # A mark in screen points, or the words saying why it was not drawn.
    def place(mark, display, request, found)
      shape = mark["shape"]
      return "Not drawn: shape must be one of #{SHAPES.join(", ")}." unless SHAPES.include?(shape)
      return "Not drawn: a label is a step number or a few plain words." if shape == "label" && no_label?(mark)

      box = mark["text"] ? by_text(mark["text"], found) : by_point(mark, display, request)
      return box if box.is_a?(String)

      too_big = box[2] > LARGEST[0] || box[3] > LARGEST[1]
      return "Not drawn: a #{shape} that big; mark one control, not an area." if too_big

      { "shape" => shape, "x" => box[0], "y" => box[1], "w" => box[2], "h" => box[3],
        "label" => self.class.label(mark["label"]), "count" => box[4] }
    end

    def by_text(text, found)
      return "Not drawn: text must be 1 to #{TEXT} characters." unless text.is_a?(String) &&
                                                                       text.strip.length.between?(1, TEXT)

      box = found[text.strip]
      return "Not drawn: “#{AgentGuard.visible(text.strip)}” is not on the screen." unless box

      [box["x"], box["y"], box["w"], box["h"], box["count"]]
    end

    def no_label?(mark) = self.class.label(mark["label"]).empty?

    # x and y (and w, h) in the pixels of the last picture; x and y are the middle.
    def by_point(mark, display, request)
      image = request["image"]
      return "Not drawn: give text, or x and y in the picture." unless %w[x y].all? { mark[_1].is_a?(Numeric) }
      return "Not drawn: there is no picture to place it in; look first." unless picture?(image)
      return "Not drawn: the app is on another display than in the last picture; look again." unless
        request["display"] == display

      # Picture pixels per screen point, across and down.
      area = request.fetch("crop", display)
      return "Not drawn: that picture is outside the display." unless on_display?(area, display)

      scale = [image[0] / area[2].to_f, image[1] / area[3].to_f]
      x, w = span(mark["x"], mark["w"], scale[0])
      y, h = span(mark["y"], mark["h"], scale[1])
      return "Not drawn: that point is outside the picture." unless inside?([x, y, w, h], image)

      on_screen([x, y, w, h], area, scale)
    end

    def on_display?(area, display)
      return false unless area.is_a?(Array) && area.size == 4 && area.all?(Numeric)

      [0, 1].all? do |i|
        area[i] >= display[i] && area[i + 2].positive? && area[i] + area[i + 2] <= display[i] + display[i + 2]
      end
    end

    def inside?(box, image)
      x, y, w, h = box
      w.positive? && h.positive? && x.between?(-w, image[0]) && y.between?(-h, image[1])
    end

    def picture?(image) = image.is_a?(Array) && image.size == 2 && image.all? { _1.is_a?(Numeric) && _1.positive? }

    # Picture pixels to screen points, from the picture's top-left corner; one place reads so.
    def on_screen(box, display, scale)
      x, y, w, h = box
      [display[0] + (x / scale[0]), display[1] + (y / scale[1]), w / scale[0], h / scale[1]].map { _1.round(1) } + [1]
    end

    # Where a box starts and how long it is, in picture pixels: the point is always its middle, of a SPOT if no
    # length is given.
    def span(middle, length, scale)
      length = SPOT * scale unless length.is_a?(Numeric)
      [middle - (length / 2.0), length]
    end

    def said(mark, asked)
      where = asked["text"] ? "“#{AgentGuard.visible(asked["text"].strip)}”" : "the point"
      many = mark["count"].to_i > 1 ? " (#{mark["count"]} places read so; the first is marked)" : ""
      label = mark["label"].empty? ? "" : " labelled “#{mark["label"]}”"
      left = asked["label"].to_s.strip.empty? || !mark["label"].empty? ? "" : " (its label was left off)"
      "Asked the app to draw a #{mark["shape"]} on #{where}#{many}#{label}#{left}."
    end

    def refuse(reason)
      raise AgentGuard::Refused, "Not drawn: #{reason}."
    end
  end
end
