# frozen_string_literal: true

module Wrangle
  # Whether the user's own words ask to copy, cut or paste: only they unlock those keys for the agent, never text on
  # the screen or the model's idea. It takes a command ("paste it here", "copy the address into notes"), not a word
  # that happens to be there ("find the cut list", "next to paste here"), and whatever is said last decides: a
  # refusal that names the action, or a bare "no", "stop" or "never mind", takes it back until it is asked again.
  module ClipboardWords
    VERBS = { copy: "copy|duplicate", cut: "cut", paste: "paste" }.freeze
    PASTING = /\bpast(?:e|es|ed|ing)\b/
    ONTO = /\b(?:into|onto|to)\b(?!\s+(?:(?:the|my)\s+)?clipboard)/
    NAMED = {
      copy: /\b(?:cop(?:y|ies|ied|ying)|duplicat)/,
      cut: /\bcut(?:s|ting)?\b/,
      paste: /#{PASTING}|\b(?:copy|copying|cut|cutting|duplicate)\b.*#{ONTO}/
    }.freeze
    # What may stand before the verb of a command.
    LEAD = /(?:(?:please|now|ok|okay|hey|wrangle|so|also|just|actually|yes|yeah|sure|alright|all\sright|and|then|go|
              go\sahead\sand|can\syou|could\syou|would\syou|will\syou|you\scan|let['’]?s|
              i\s(?:want|need)(?:\syou)?\sto|i['’]d\slike(?:\syou)?\sto|(?:in|on)(?:\sthe)?\s[\w-]+|
              (?:click|press|choose|hit|tap|do)(?:\son)?(?:\sthe|\sa)?)\b\s*)*/x
    # "and paste" is a command only after another one: not in "read the copy and paste section".
    ACTION = /\A#{LEAD}(?:select|highlight|copy|cut|paste|duplicate|click|double[-\s]click|open|go|switch|focus|press|
                        tap|choose|scroll|move|type|grab|take|put)\b/x
    QUESTION = /\A(?:how|what|why|where|when|which|do\si|can\si|should\si)\b/
    JOINT = /\b(?:and|then|after\sthat)\b|&/
    TEXT_MOVE = /\A#{LEAD}move\s+(?:(?:the|this|that|my)\s+)?(?:[\w'’]+\s+){0,2}?
                 (?:words?|sentences?|paragraphs?|lines?|text|selection|address|title|link)\b.*
                 \b(?:to|into|above|below|before|after)\b/x
    NEGATION = /\b(?:don['’]?t|do\snot|does\snot|did\snot|never(?:mind)?|not|no|nope|nah|stop|cancel|can['’]?t|cannot|
                  won['’]?t|shouldn['’]?t|mustn['’]?t|doesn['’]?t|didn['’]?t|isn['’]?t|instead\sof|rather\sthan|
                  avoid|without|scratch|forget)\b/x
    # A refusal that names nothing else is about whatever was asked.
    BARE = /\A(?:(?:don['’]?t|do\snot|never(?:mind)?|mind|not|no|nope|nah|stop|cancel|scratch|forget|please|actually|
              wait|do|doing|that|it|this|one|yet|about|just|the|thanks|now|leave|skip|hold|on)\b\s*)+\z/x
    # A "don't" cut off by a comma still governs what follows: "do not, under any circumstances, paste".
    DANGLING = /\b(?:don['’]?t|do\snot|never|not)\z/
    REPORTED = /\b(?:says?|said|saying|reads|labell?ed|called|titled|named)\z/

    module_function

    def asked?(verb, spoken)
      text = spoken.to_s.downcase.gsub(/"[^"]*"|“[^”]*”/, " ")
      text.split(/(?<=[.!?])\s+|\n/).reduce(false) { |asked, sentence| after(verb, sentence, asked) }
    end

    def after(verb, sentence, asked)
      parts = sentence.split(/[,:;]|\bbut\b/).map { _1.delete(".!?").strip }.reject(&:empty?)
      negated = false
      parts.each_with_index do |part, at|
        next asked &&= !taken_back?(verb, part) if negated
        next if correction?(part, parts[at + 1])

        no = part.index(NEGATION)
        said = no ? part[0...no] : part
        asked = true if !(at.positive? && parts[at - 1].match?(REPORTED)) && command?(verb, said)
        asked = false if no && taken_back?(verb, part[no..])
        negated = part.match?(DANGLING)
      end
      asked
    end

    # "No, into TextEdit" puts something right; "no" alone, or "no, don't", takes it back.
    def correction?(part, following)
      part.match?(/\A(?:no|nope|nah)\z/) && !following.nil? && !following.match?(NEGATION) && !following.match?(BARE)
    end

    def command?(verb, said)
      return false if said.match?(QUESTION)

      joints = said.to_enum(:scan, JOINT).map { Regexp.last_match }
      starts = [said] + joints.reject.with_index { |joint, _| !said[0...joint.begin(0)].match?(ACTION) }
                              .map { said[_1.end(0)..].strip }
      starts.any? { command_at?(verb, _1) }
    end

    def command_at?(verb, said)
      return true if said.match?(/\A#{LEAD}(?:#{VERBS.fetch(verb)})\b/)
      return true if verb != :copy && said.match?(TEXT_MOVE)
      # Pasting something means having it: the agent may copy it first.
      return command_at?(:paste, said) if verb == :copy && said.match?(PASTING)

      # "copy the address into the notes field" asks for the paste too.
      verb == :paste && said.match?(/\A#{LEAD}(?:copy|cut|duplicate)\b.*#{ONTO}/)
    end

    # A refused part has nothing to say for the verb unless it names it, or names nothing at all.
    def taken_back?(verb, refusal) = refusal.match?(NAMED.fetch(verb)) || refusal.strip.match?(BARE)
  end
end
