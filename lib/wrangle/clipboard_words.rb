# frozen_string_literal: true

module Wrangle
  # Whether the user's own words plainly ask to copy, cut or paste. Then the agent presses those keys without a
  # question. Anything less clear is asked about, so a sentence this reads wrongly costs one "yes" and never pastes
  # on its own: any "no" or "don't" anywhere, a word that only happens to be there, or nothing said at all.
  module ClipboardWords
    VERBS = { copy: "copy|duplicate", cut: "cut", paste: "paste" }.freeze
    PASTING = /\bpast(?:e|es|ed|ing)\b/
    ONTO = /\b(?:into|onto)\b(?!\s+(?:(?:the|my)\s+)?clipboard)|
            \bto\s+(?:(?:the|my|a)\s+)?(?:\w+\s+){0,2}(?:field|box|note|notes|document|editor|message|cell)\b/x
    # What may stand before the verb of a command.
    LEAD = /(?:(?:please|now|ok|okay|hey|wrangle|so|also|just|actually|yes|yeah|sure|alright|all\sright|and|then|go|
              go\sahead\sand|can\syou|could\syou|would\syou|will\syou|you\scan|let['’]?s|
              i\s(?:want|need)(?:\syou)?\sto|i['’]d\slike(?:\syou)?\sto|(?:in|on)(?:\sthe)?\s[\w-]+|
              (?:click|press|choose|hit|tap|do)(?:\son)?(?:\sthe|\sa)?)\b\s*)*/x
    JOINT = /\b(?:and|then|after\sthat)\b|&/
    QUESTION = /\A(?:how|what|why|where|when|which|do\si|can\si|should\si)\b/
    NEGATION = /\b(?:don['’]?t|do\snot|does\snot|did\snot|never(?:mind)?|not|no|nope|nah|stop|cancel|can['’]?t|cannot|
                  won['’]?t|shouldn['’]?t|mustn['’]?t|doesn['’]?t|didn['’]?t|isn['’]?t|instead\sof|rather\sthan|
                  avoid|without|scratch|forget|leave|skip|ignore|undo|later|wait|hold\son|changed\smy\smind|
                  myself|wrong)\b/x
    # What a bare "and copy" or "then paste" may follow.
    AFTER = /\A#{LEAD}(?:select|highlight|copy|cut|click|focus|switch|go)\b/
    REPORTED = /\b(?:says?|said|saying|reads|labell?ed|called|titled|named)\z/
    TEXT_MOVE = /\A#{LEAD}move\s+(?:(?:the|this|that|my)\s+)?(?:\w+\s+)?
                 (?:word|sentence|paragraph|line|text|selection|address)s?\s+(?:to|into|above|below|before|after)\b/x

    module_function

    def asked?(verb, spoken)
      text = spoken.to_s.downcase.gsub(/"[^"]*"|“[^”]*”/, " ")
      return false if text.match?(NEGATION)
      # "Just copy it" takes a paste back.
      return false if verb == :paste && text.match?(/\b(?:just|only)\s+(?:copy|cut)\b/)

      parts = text.split(/(?<=[.!?])\s+|\n|[,:;]|\bbut\b/).map { _1.delete(".!?").strip }.reject(&:empty?)
      parts.each_with_index.any? do |part, at|
        !(at.positive? && parts[at - 1].match?(REPORTED)) && command?(verb, part)
      end
    end

    # The command starts the clause, or follows "and" or "then" with something to act on: "find it and copy it",
    # not "read the copy and paste section".
    def command?(verb, said)
      return false if said.match?(QUESTION)

      later = said.to_enum(:scan, JOINT).map { said[Regexp.last_match.end(0)..].strip }
      command_at?(verb, said) ||
        later.any? { _1.match?(/\A(?:#{VERBS.fetch(verb)})\s+(?:it|that|this|them|these|those|the\s)/) } ||
        (said.match?(AFTER) && later.any? { _1.match?(/\A(?:#{VERBS.fetch(verb)})(?:\s+(?:here|there))?\z/) })
    end

    def command_at?(verb, said)
      return true if said.match?(/\A#{LEAD}(?:#{VERBS.fetch(verb)})\b/)
      return true if verb != :copy && said.match?(TEXT_MOVE)
      # Pasting something means having it: the agent may copy it first.
      return command?(:paste, said) if verb == :copy && said.match?(PASTING)

      # "copy the address into the notes field" asks for the paste too.
      verb == :paste && said.match?(/\A#{LEAD}(?:copy|cut|duplicate)\b.*#{ONTO}/)
    end
  end
end
