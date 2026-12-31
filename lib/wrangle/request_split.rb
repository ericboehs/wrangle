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

    # "And send it" at the very end of the text was most likely meant as a command. Wrangle knows none like it, so it
    # is cut off as a part of its own, with its "and", which refuses the request or hands it to the agent. When in
    # doubt it counts: refusing is better than typing it. "Post it on Friday" is text.
    ENDING = /(?:,\s*(?:and\s+)?|\band\s+)
              (?<command>(?:(?:please|now|just|also|uh+|um+|go\s+ahead\s+and)\b,?\s+)*
                (?:send|submit|post|delete|undo|save|reply|publish)
                (?:\s+(?:it|this|that|them|these|those|everything|(?:the|this|that|these|those|my)\s+\S+(?:\s+\S+)?))?
                (?:\s+(?:off|away|again))?
                (?:\s+(?:to|in)\s+\S+(?:\s+\S+){0,2})?
                (?:,?\s+(?:please|now|right\s+away|for\s+me|thanks|thank\s+you|ok|okay))*)
              [\s,.!?;]*\z/ix

    module_function

    def parts(request)
      start = 0
      gaps = gaps(request)
      ends = [*gaps.drop(1).map(&:first), request.length]
      parts = gaps.zip(ends).filter_map do |(from, to, after), following|
        part = request[start...from]
        next if part.match?(TYPING) && text?(request[to...following], after)
        next if number_gap?(part, request[from...to], request[to...following])
        next if part.match?(/\A\s*(?:skip|rewind|fast[ -]forward|go)\b.* (?:minutes?|hundred)\z/i) &&
                request[from...to].strip.casecmp?("and") &&
                request[to...following].match?(/\A(?:a half|.+ seconds?)[.?!]*\z/i)

        start = to
        part
      end
      [*parts, request[start..]].flat_map { |part| part.match?(TYPING) ? ending(part) : [part] }
    end

    # A separator inside a spoken count belongs to the label, never to the next command.
    def number_gap?(part, gap, rest)
      return false unless part.match?(/\A\s*(?:(?:double|right) )?click /i)
      return true if gap == "," && part.match?(/\d\z/) && rest.match?(/\A\d{3}\b/)

      gap.strip.casecmp?("and") && part.match?(/\bhundred\z/i) &&
        rest.match?(/\A(?:one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|
                    sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety)\b/ix)
    end

    def ending(part)
      found = part.match(ENDING) or return [part]
      [found.pre_match, "and #{found[:command]}"]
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
