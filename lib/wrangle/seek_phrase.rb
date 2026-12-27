# frozen_string_literal: true

module Wrangle
  # Time in a video, never a chapter, an ad, a song or browser history.
  module SeekPhrase
    REQUEST = /\A(?<verb>skip(?: forward| ahead| back)?|fast[ -]forward|rewind|go forward|go back)(?: (?<time>.+))?\z/
    SMALL = %w[zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen
               sixteen seventeen eighteen nineteen].freeze
    TENS = %w[twenty thirty forty fifty sixty seventy eighty ninety].freeze

    module_function

    VIDEO = /(?:the (?:youtube )?video|youtube)/

    def read(phrase, alone:, focused:)
      words = phrase.sub(/\A(skip|rewind|fast[ -]forward|jump|start|play|restart|go) #{VIDEO}(?= |\z)/, '\1')
                    .sub(/ (?:on|in|of) #{VIDEO}\z/, "")
      named = words != phrase
      return if !named && ["restart", "go to the beginning", "play from the beginning"].include?(words)

      steps = relative(words) || (absolute(words) if alone)
      return unless steps && (named || focused&.call)

      seconds = steps.first["seconds"]
      raise Instant::Never, "skip between 1 second and 10 minutes" if seconds && !(1..600).cover?(seconds.abs)

      steps.first["app"] = "YouTube" if named
      steps
    end

    def relative(phrase)
      phrase = "skip #{phrase} seconds" if phrase.match?(/\A(?:forward|back) \d{1,3}\z/)
      match = REQUEST.match(phrase) or return
      return if !match[:time] && ["skip", "go forward", "go back"].include?(match[:verb])

      seconds = match[:time] ? duration(match[:time]) : 10
      return unless seconds

      seconds = -seconds if match[:verb].end_with?("back", "rewind")
      [{ "action" => "seek", "seconds" => seconds }]
    end

    def absolute(phrase)
      case phrase
      when "start from the beginning", "start over", "restart", "go to the beginning"
        [{ "action" => "seek", "at" => 0 }]
      when "play it from the beginning", "play from the beginning"
        [{ "action" => "seek", "at" => 0, "play" => true }]
      when /\A(?:skip|go|jump) to (.+)\z/
        seconds = timestamp(Regexp.last_match(1)) or return
        [{ "action" => "seek", "at" => seconds }]
      end
    end

    # A bare 230 could mean seconds or a clock. Require two fields, or an explicit unit.
    def timestamp(time)
      case time
      when /\A(\d{1,3}):([0-5]\d):([0-5]\d)\z/
        Regexp.last_match.captures.reduce(0) { |total, field| (total * 60) + field.to_i }
      when /\A(\d{1,4})[:. ]([0-5]\d)\z/
        (Regexp.last_match(1).to_i * 60) + Regexp.last_match(2).to_i
      when /\Aminute (.+)\z/, /\Athe (.+) minute mark\z/
        number(Regexp.last_match(1))&.*(60)
      when /\A(.+?) minutes? (.+?)(?: seconds?)?\z/,
           /\A(#{SMALL.join("|")}) (#{TENS.first(4).join("|")})\z/
        clock(*Regexp.last_match.captures)
      else duration(time)
      end
    end

    def clock(left, right)
      minutes = number(left)
      seconds = number(right)
      (minutes * 60) + seconds if minutes && seconds && seconds < 60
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
