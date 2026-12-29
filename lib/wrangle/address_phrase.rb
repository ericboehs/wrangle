# frozen_string_literal: true

module Wrangle
  # Recognize the whole request before splitting it. In particular, never leave a free-standing type step behind.
  module AddressPhrase
    class Invalid < Instant::Never; end

    BAR = /(?:the\s+)?(?:address|url)\s+bar\b/i
    FOCUS = /\A(?:go to|open|focus(?: on)?)\s+#{BAR}/i
    SPELLING = /(?:\A|,?\s+)((?:[a-z][- ]+){2,}[a-z])\z/i
    ENTER = /,?\s+and\s+press\s+(?:enter|return)\z/i
    ERROR = "Say ‘type WORDS in the address bar’ by itself, with no special URL scheme"

    module_function

    def step(words)
      return unless words.gsub(Spoken::QUOTE, "").match?(BAR) && words.match?(/\A(?:type|go to|open|focus)\b/i)

      words = words.sub(/[.?!]\z/, "").sub(/,?\s+please\z/i, "")
      enter = words.match?(ENTER)
      words = words.sub(ENTER, "")
      text = literal(words)
      return { "action" => "address" } if !text && !enter
      raise Invalid, ERROR unless safe?(text)

      { "action" => "address", "text" => text, "enter" => (true if enter) }.compact
    end

    def literal(words)
      if words.match?(FOCUS)
        rest = words.sub(FOCUS, "")
        return if rest.empty?

        text = rest[/\A,?\s+(?:and\s+)?(?:just\s+)?type\s+(.+)\z/i, 1]
      else
        tail = words[SPELLING, 1]
        text = words.sub(SPELLING, "")[/\Atype\s+(.+)\s+in(?:to)?\s+#{BAR}\z/i, 1]
      end
      raise Invalid, ERROR unless text

      letters = tail || text[SPELLING, 1]
      letters ? letters.delete(" -").downcase : text.sub(/\A["“](.+)["”]\z/, '\1')
    end

    def safe?(text)
      text && !text.strip.empty? && !text.match?(/[[:cntrl:]]|\b(?:then|and)\s+(?:click|type|press|open)\b/i) &&
        !text.gsub(/[[:space:]]/, "").match?(%r{\A(?!https?://)[a-z][a-z0-9+.-]*:}i)
    end
  end
end
