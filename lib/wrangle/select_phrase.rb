# frozen_string_literal: true

module Wrangle
  # Reads "select the word budget", 'select "Main Street"', "select the second paragraph", 'select from "Dear" to
  # "Yours"' into a step for this Mac. Words of more than one word need quotes, so that a loose request ("select the
  # paragraph about money", "select the first row") is left to the agent, which can see the screen.
  module SelectPhrase
    NUMBERS = %w[first second third fourth fifth sixth seventh eighth ninth tenth]
              .each_with_index.to_h { |word, index| [word, index + 1] }.merge("last" => -1, "only" => 1).freeze
    NUMBER = /(?:(?<number>#{NUMBERS.keys.join("|")}|\d{1,3}(?:st|nd|rd|th))\s+)?/
    QUOTED = /["“][^"”]+["”]/
    WORD = /[^\s"“”]+/
    FROM = /\A(?:the\s+)?#{NUMBER}(?:text\s+)?from\s+(?<says>#{QUOTED})\s+(?:to|through|until)\s+(?<to>#{QUOTED})\z/i
    UNIT_WITH = /\A(?:the\s+)?#{NUMBER}(?<unit>sentence|paragraph)\s+(?:with|containing|that\s+says|saying)\s+
                 (?:the\s+word\s+)?(?<says>#{QUOTED}|(?!(?:the|a|an|my|it|this|that)\z)#{WORD})\z/ix
    UNIT = /\A(?:the\s+)?#{NUMBER}(?<unit>word|sentence|paragraph)\z/i
    WORDS = /\A(?:the\s+)?#{NUMBER}(?:(?:words?|phrase|text)\s+)?(?<says>#{QUOTED})\z/i
    ONE_WORD = /\A(?:the\s+)?#{NUMBER}word\s+(?<says>#{WORD})\z/i

    module_function

    # A step, or nil when it is not one of these.
    def step(part)
      wanted = part[/\Aselect\s+(.+?)[.]?\z/im, 1] or return
      found = [FROM, UNIT_WITH, UNIT, WORDS, ONE_WORD].lazy.filter_map { wanted.match(_1) }.first or return
      fields = found.named_captures.compact
      # "the paragraph": which one is not said.
      return unless fields["says"] || fields["number"]

      { "action" => "select", "says" => plain(fields["says"]), "to" => plain(fields["to"]),
        "unit" => fields["unit"]&.downcase, "number" => number(fields["number"]) }.compact
    end

    def plain(text) = text && text.delete_prefix('"').delete_suffix('"').delete_prefix("“").delete_suffix("”")

    # Which of several places that say a click's words, as a question puts it.
    def which(number)
      return "" unless number

      number == -1 ? " (the last of several)" : " (number #{number} of several, from the top)"
    end

    def number(word) = word && (NUMBERS[word.downcase] || word.to_i)
  end
end
