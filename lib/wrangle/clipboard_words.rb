# frozen_string_literal: true

module Wrangle
  # Whether the user's own words ask to copy, cut or paste: only they unlock those keys for the agent, never text on
  # the screen or the model's idea. The last sentence that speaks of it decides, so "no, don't paste" takes it back.
  module ClipboardWords
    PASTE = /past(?:e|es|ed|ing)/
    MOVE = /move(?!\s+to\b)|moving(?!\s+to\b)/
    # "copy the address into the notes field" asks for the paste too; "copy it to the clipboard" does not.
    CARRY = /\b(?:copy|cut|duplicate|#{MOVE})\b.*\b(?:into|onto|to)\b(?!\s+(?:(?:the|my)\s+)?clipboard)/
    ASKS = {
      copy: /\b(?:cop(?:y|ies|ied|ying)|duplicate|grab|#{MOVE}|#{PASTE})\b/,
      cut: /\b(?:cut|cutting|#{MOVE})\b/,
      paste: /\b#{PASTE}\b|#{CARRY}/
    }.freeze
    NOT = /\b(?:don['’]?t|do\s+not|never|without|not|no|stop|cancel|instead\s+of)\s+(?:(?:to|the|that|it|you|yet)\s+)?
           (?:(?:copy|cut|paste)(?:,|\s+and|\s+or|\s+then)+\s+)*(?:cop(?:y|ying)|cut(?:ting)?|mov(?:e|ing)|#{PASTE})\b/x

    module_function

    def asked?(verb, spoken)
      last = spoken.to_s.downcase.lines.map { [_1, _1.gsub(NOT, " ")] }.reverse
                   .find { |said, _| said.match?(ASKS.fetch(verb)) }
      last ? last[1].match?(ASKS.fetch(verb)) : false
    end
  end
end
