# frozen_string_literal: true

module Wrangle
  # Filtering page text the way grep does, so a match can bring the lines around it.
  #
  # A page's text is one line per block, and the line that matches is often not the line that
  # explains it: a date matches, and the title it belongs to sits two lines above. With context, the
  # reader gets the record and not just the cell.
  module TextFilter
    SEPARATOR = "--"

    module_function

    # The lines matching `pattern` (case-insensitive), each with up to `context` lines on either
    # side. Overlapping or touching windows merge; separate groups are split by "--", as grep -C does.
    def grep(lines, pattern, context: 0)
      raise ArgumentError, "context must be a non-negative integer" unless context.is_a?(Integer) && !context.negative?

      matcher = pattern.is_a?(Regexp) ? pattern : Regexp.new(pattern, Regexp::IGNORECASE)
      hits = lines.each_index.select { |index| lines[index].match?(matcher) }
      return hits.map { |index| lines[index] } if context.zero?

      windows(hits, context, lines.length).each_with_index.flat_map do |(from, to), group|
        (group.zero? ? [] : [SEPARATOR]) + lines[from..to]
      end
    end

    def windows(hits, context, length)
      hits.each_with_object([]) do |index, merged|
        from = [index - context, 0].max
        to = [index + context, length - 1].min
        if merged.any? && from <= merged.last[1] + 1
          merged.last[1] = [merged.last[1], to].max
        else
          merged << [from, to]
        end
      end
    end
  end
end
