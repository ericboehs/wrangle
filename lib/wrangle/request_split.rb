# frozen_string_literal: true

require_relative "tab_phrase"

module Wrangle
  # Cuts a plain request into its parts at "then", "and" and commas. Quotes are masked by the caller. What follows
  # "type" is the user's own words, so there only a "then" cuts, or an "and" or comma right before a command. It goes
  # by the words alone, never by the app in front or the platform, so everyone who reads a request gets the same parts.
  module RequestSplit
    SEPARATOR = /\s*(?:,\s*(?:and\s+)?(?:then\s+)?|\band then\b|\bthen\b|\band\b)\s*/i
    TYPING = /\A\s*type(?:\s|\z)/i
    # A verb with something after it. "Hit the road" counts too: it is refused, as a command nobody knows, rather
    # than typed when it was meant as one.
    COMMAND = /\A(?:(?:please|now)\s+)*(?:press|hit|(?:(?:double|right)[\s-])?click|scroll|type|open|launch|hide|
                switch\s+to)\s+\S/ix
    # Any other phrase counts only whole, and only one that starts with a verb and has an object: "paste it", but
    # not "paste", which is as likely a word of the text ("copy and paste").
    VERB = /\A(?:select|close|reopen|zoom|reset|copy|cut|paste|page)\s+\S/
    GO_TO = /\Ago\s+to\s+(.+)\z/i

    module_function

    def parts(request)
      start = 0
      gaps = gaps(request)
      ends = [*gaps.drop(1).map(&:first), request.length]
      parts = gaps.zip(ends).filter_map do |(from, to, after), following|
        part = request[start...from]
        next if part.match?(TYPING) && text?(request[to...following], after)

        start = to
        part
      end
      [*parts, request[start..]]
    end

    # Whether what follows a gap is more of the text being typed. A gap at the very end is the text's own too.
    def text?(clause, after) = clause.strip.empty? || !(after || command?(clause))

    # Each run of separators as [from, to, whether it says "then"]. In "now and then, then press Return" the first
    # "then" belongs to the text.
    def gaps(request)
      found = []
      request.scan(SEPARATOR) do
        from, to = Regexp.last_match.offset(0)
        after = Regexp.last_match[0].match?(/then/i)
        if found.any? && found.last[1] == from && !(after && found.last[2])
          found.last[1] = to
          found.last[2] ||= after
        else
          found << [from, to, after]
        end
      end
      found
    end

    def command?(clause)
      clause = clause.strip
      return true if clause.match?(COMMAND)

      phrase = clause.downcase.sub(/[.?!]+\z/, "").squeeze(" ")
      place = phrase[GO_TO, 1]
      return place.match?(Instant::HOST) || !TabPhrase.read(phrase).nil? if place

      phrase.match?(VERB) && (Instant::KEYS.key?(phrase) || Instant::ALSO.key?(phrase) || !TabPhrase.read(phrase).nil?)
    end
  end
end
