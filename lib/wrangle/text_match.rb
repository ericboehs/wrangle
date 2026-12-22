# frozen_string_literal: true

module Wrangle
  # Finds a name among the lines of text read off a window, as `VNCSays` does on the Mac: a line that is the
  # name first, else the name as whole words inside a line. A trailing ellipsis does not count. A name that is
  # there more than once is refused, never guessed. Lines are hashes of text, x, y, w and h.
  module TextMatch
    module_function

    # Lowercased, whitespace collapsed, and a trailing "…" or "..." left out.
    def normalize(text)
      text = text.to_s.downcase.split.join(" ")
      text = text.sub(/\s*(?:…|\.\.\.)\z/, "") while text.match?(/(?:…|\.\.\.)\z/)
      text
    end

    # Every place, in reading order: whole lines, and the words inside a line by the reader's own word boxes,
    # else by their share of its letters.
    def matches(query, lines)
      wanted = normalize(query).split
      return [] if wanted.empty?

      lines.flat_map do |line|
        next [line.merge("exact" => true)] if normalize(line["text"]) == wanted.join(" ")

        words = line["text"].to_s.split
        tokens = words.map { normalize(_1) }
        (0..(tokens.length - wanted.length)).select { tokens[_1, wanted.length] == wanted }
                                            .map { |start| inside(line, words, start, wanted.length) }
      end
    end

    # [:found, match], [:twice, matches] or [:none]. Exact lines beat words inside lines.
    def choose(query, lines)
      found = matches(query, lines)
      exact = found.select { _1["exact"] }
      pool = exact.any? ? exact : found
      return [:none] if pool.empty?

      pool.one? ? [:found, pool.first] : [:twice, pool]
    end

    def inside(line, words, start, count)
      boxes = own_boxes(line, words)
      return around(line, boxes[start, count]) if boxes

      total = [1, words.sum(&:length) + words.length - 1].max
      before = words.first(start).sum { _1.length + 1 }
      within = words[start, count].sum(&:length) + count - 1
      line.merge("exact" => false, "x" => line["x"] + (line["w"] * before / total),
                 "w" => [1, line["w"] * within / total].max)
    end

    # The reader's word boxes, when its words are the line's.
    def own_boxes(line, words)
      boxes = line["words"]
      boxes if boxes && boxes.map { normalize(_1["text"]) } == words.map { normalize(_1) }
    end

    def around(line, boxes)
      left = boxes.map { _1["x"] }.min
      top = boxes.map { _1["y"] }.min
      right = boxes.map { _1["x"] + _1["w"] }.max
      bottom = boxes.map { _1["y"] + _1["h"] }.max
      line.merge("exact" => false, "x" => left, "y" => top, "w" => right - left, "h" => bottom - top)
    end
  end
end
