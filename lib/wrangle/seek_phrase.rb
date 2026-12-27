# frozen_string_literal: true

module Wrangle
  # Only relative times: never a chapter, an ad, a song or browser history.
  module SeekPhrase
    REQUEST = /\A(?<verb>skip(?: forward| ahead| back)?|fast[ -]forward|rewind|go forward|go back)(?: (?<time>.+))?\z/
    SMALL = %w[zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen
               sixteen seventeen eighteen nineteen].freeze
    TENS = %w[twenty thirty forty fifty sixty seventy eighty ninety].freeze

    module_function

    def read(phrase)
      match = REQUEST.match(phrase) or return
      return if !match[:time] && ["skip", "go forward", "go back"].include?(match[:verb])

      seconds = match[:time] ? duration(match[:time]) : 10
      return unless seconds
      raise Instant::Never, "skip between 1 second and 10 minutes" unless (1..600).cover?(seconds)

      seconds = -seconds if match[:verb].end_with?("back", "rewind")
      [{ "action" => "seek", "seconds" => seconds }]
    end

    def duration(time)
      found = /\A(.+?) (seconds?|minutes?)( and a half)?\z/.match(time) or return
      return if found[3] && found[2].start_with?("second")

      count = number(found[1]) or return
      return count if found[2].start_with?("second")

      (count * 60) + (found[3] ? 30 : 0)
    end

    def number(words)
      return words.to_i if words.match?(/\A\d+\z/)
      return 1 if words == "a"

      hundreds = /\A(\w+) hundred(?: (?:and )?(.+))?\z/.match(words)
      return under_hundred(words) unless hundreds

      high = hundreds[1] == "a" ? 1 : SMALL.index(hundreds[1])
      low = hundreds[2] ? under_hundred(hundreds[2]) : 0
      (high * 100) + low if high && low
    end

    def under_hundred(words)
      return SMALL.index(words) if SMALL.include?(words)

      tens, ones = words.split(/[ -]/, 2)
      base = TENS.index(tens) or return
      digit = ones ? SMALL.index(ones) : 0
      ((base + 2) * 10) + digit if digit && digit < 10
    end
  end
end
