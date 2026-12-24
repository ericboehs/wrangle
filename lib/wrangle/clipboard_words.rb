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
    LEAD = /(?:(?:please|now|ok|okay|hey|wrangle|so|also|just|actually|yes|yeah|sure|alright|all\sright|and|then|
              go\sahead\sand|can\syou|could\syou|would\syou|will\syou|you\scan|let['’]?s|
              i\s(?:want|need)(?:\syou)?\sto|i['’]d\slike(?:\syou)?\sto|
              (?:click|press|choose|hit|tap|do)(?:\son)?(?:\sthe|\sa)?)\b\s*)*/x
    START = /(?:\A|\band\b|\bthen\b|\bafter\sthat\b|&)\s*/x
    NEGATION = /\b(?:don['’]?t|do\snot|does\snot|did\snot|never(?:mind)?|not|no|nope|nah|stop|cancel|can['’]?t|cannot|
                  won['’]?t|shouldn['’]?t|mustn['’]?t|doesn['’]?t|didn['’]?t|isn['’]?t|instead\sof|rather\sthan|
                  avoid|without|scratch|forget)\b/x
    # A refusal that names nothing else is about whatever was asked.
    BARE = /\A(?:(?:don['’]?t|do\snot|never(?:mind)?|mind|not|no|nope|nah|stop|cancel|scratch|forget|please|actually|
              wait|do|doing|that|it|this|one|yet|about|just|the|thanks|now)\b\s*)+\z/x
    REPORTED = /\b(?:says?|said|saying|reads|labell?ed|called|titled|named)\z/

    module_function

    def asked?(verb, spoken)
      text = spoken.to_s.downcase.gsub(/"[^"]*"|“[^”]*”/, " ")
      text.split(/(?<=[.!?])\s+|\n/).reduce(false) { |asked, sentence| after(verb, sentence, asked) }
    end

    def after(verb, sentence, asked)
      before = ""
      sentence.split(/[,:;]|\bbut\b/).map { _1.delete(".!?").strip }.reject(&:empty?).each do |part|
        no = part.index(NEGATION)
        asked = true if !before.match?(REPORTED) && command?(verb, no ? part[0...no] : part)
        asked = false if no && taken_back?(verb, part[no..])
        before = part
      end
      asked
    end

    def command?(verb, said)
      return true if said.match?(/#{START}#{LEAD}(?:#{VERBS.fetch(verb)})\b/)
      # Pasting something means having it: the agent may copy it first.
      return command?(:paste, said) if verb == :copy && said.match?(PASTING)

      # "copy the address into the notes field" asks for the paste too.
      verb == :paste && said.match?(/#{START}#{LEAD}(?:copy|cut|duplicate)\b.*#{ONTO}/)
    end

    def taken_back?(verb, refusal) = refusal.match?(NAMED.fetch(verb)) || refusal.strip.match?(BARE)
  end
end
