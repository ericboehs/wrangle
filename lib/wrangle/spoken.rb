# frozen_string_literal: true

module Wrangle
  # What a recognizer wrote, as `wrangle do` reads a request. The same rules as the Mac app's Spoken.swift and
  # clean() in Voice.swift (keep them together), plus spellings the Linux recognizer gets wrong. Parakeet writes
  # sentences: "Press Command-Shift-T.", "Double-click Save.", "Open GitHub dot com. Then hide Slack." Quoted text
  # is kept as said.
  module Spoken
    TLD = "com|org|net|io|dev|app|gov|edu|co|ai|us"
    QUOTE = /"[^"]*"|“[^”]*”/
    RULES = [
      [/\b(double|right)-(click)\b/i, '\1 \2'],
      # "github dot com", at the end of a clause: an address, not words to type.
      [/\s+dot\s+(#{TLD})\b(?=\s*(?:[.,!?]|\z|\s(?:then|and)\b))/io, '.\1'],
      # Both recognizers write "open github dot com" as "Opengithub.com" or "OpenGitHub.com".
      [/(\A|,\s*|\b(?:then|and)\s+)(open)(?=[a-z0-9-]+\.(?:#{TLD})\b)/io, '\1\2 '],
      # A sentence that ends before another command, as Parakeet writes two of them.
      [/[.!?;]+\s+(?=(?:then|press|hit|click|(?:double|right)\s+click|type|open|hide|scroll|switch\s+to|
                    go\s+to\s+\S+\.\w+)\b)/ix, ", "],
      [/\s{2,}/, " "]
    ].freeze
    # "And", "go" and the like begin ordinary sentences too, so after "type" they are left as said.
    SENTENCE = /\G((?:(?!\btype\b).)*?)[.!?;]+\s+(?=(?:and|go|switch|double|right)\b)/im
    # Where words to type that hold a quote are over: a "then", or another command.
    TYPED = /\bthen\b|(?:[,.!?;]|\band)\s+(?:press|hit|(?:(?:double|right)\s+)?click|open|launch|hide|scroll|
             switch\s+to)\b/ix
    # Names Parakeet spells as it hears them, on Linux. Only whole words outside quotes.
    NAMES = { /\bghost(?:y|ie|ee)\b/i => "Ghostty" }.freeze
    # command-shift-T: keys held together, as the words "command shift T". "shift-work" is a word.
    MOD = "command|cmd|control|ctrl|option|alt|shift|super"
    HELD = /\b(?:#{MOD})(?:-(?:#{MOD}))*-(?:[a-z0-9]|f\d{1,2}|enter|return|escape|esc|tab|space|backspace|delete|
            up|down|left|right|home|end)\b/ix
    CLAUSE = /\A(\s*)click\s+(?:on\s+)?the\s+(.+?)\s+(?:button|link|menu)(\s*)\z/im
    SEPARATOR = /"[^"]*"|“[^”]*”|,|\b(?:then|and)\b/i

    # One sound or phrase. Kept in step with Session.filler in VoiceCore.
    SOUNDS = ["hm+", "mh+m+", "mm+", "u+h+", "u+m+", "e+r+", "a+h+", "o+h+", "hu+h+",
              "okay", "ok", "alright", "all right", "yeah"].freeze
    POLITE = ["thank you very much", "thank you", "thanks", "you re welcome", "youre welcome", "you are welcome",
              "bye", "goodbye", "good bye", "cool", "nice", "great", "wow"].freeze
    # How people start a spoken request. Never part of a name: "uh.edu", "uh-oh".
    # Praise and thanks only before a pause: "nice cut" is no request to cut.
    LEAD_IN = /\A(?:(?:#{SOUNDS.join("|").gsub(" ", "\\s")}|so|hey|now|please|wrangle|
                    (?:can|could|would|will)\syou|
                    (?:#{POLITE.join("|").gsub(" ", "\\s")}|you['’]re\swelcome|awesome|perfect)(?=[,.!]))
                    \b(?![.-]\w)[,.!]?\s*)+/ix
    FILLERS = (SOUNDS + POLITE).freeze
    FILLER = /#{FILLERS.join("|")}/io

    module_function

    def filler?(text)
      words = text.gsub(/[^\p{L}\p{Nd}]+/, " ").strip
      words.empty? || words.match?(/\A(?:#{FILLER}(?: |\z))+\z/o)
    end

    # The transcript as a request: spoken, then clean.
    def request(transcript) = clean(spoken(transcript.to_s))

    def spoken(transcript)
      typing = false
      outside_quotes(transcript) do |part|
        text = part.gsub(HELD) { _1.tr("-", " ") }
        text = RULES.reduce(text) { |done, (pattern, with)| done.gsub(pattern, with) }
        text, typing = sentences(text, typing)
        NAMES.reduce(text) { |done, (pattern, name)| done.gsub(pattern, name) }
      end
    end

    # Text between two quotes, and whether what comes after it is still being typed.
    def sentences(text, typing)
      from = typing ? text.index(TYPED) : 0
      return [text, true] unless from

      rest = text[from..].gsub(SENTENCE, '\1, ')
      typed = rest.rindex(/\btype\b/i)
      [text[0...from] + rest, !typed.nil? && !rest[typed..].match?(TYPED)]
    end

    # No closing full stop, and "click the Send button" as "click Send", in whole clauses only.
    def clean(transcript)
      text = transcript.strip
      text = text[0...-1] if text.end_with?(".", "!", "?")
      result = +""
      start = 0
      text.scan(SEPARATOR) do
        match = Regexp.last_match
        next if match[0].start_with?('"', "“")

        result << clause(text[start...match.begin(0)]) << match[0]
        start = match.end(0)
      end
      (result << clause(text[start..])).strip
    end

    def clause(part) = part.sub(CLAUSE, '\1click \2\3')

    def outside_quotes(text)
      result = +""
      start = 0
      text.scan(QUOTE) do
        match = Regexp.last_match
        result << yield(text[start...match.begin(0)]) << match[0]
        start = match.end(0)
      end
      result << yield(text[start..])
    end
  end
end
