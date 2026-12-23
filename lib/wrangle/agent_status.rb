# frozen_string_literal: true

module Wrangle
  # Natural ways to ask one of the user's agents how it is doing ("what's Builder doing", "check on Wrangler",
  # "Builder status"), and the fillers spoken before "ask" or "tell". Only a live session named unmistakably counts;
  # anything else is left for the request's usual route.
  module AgentStatus
    # Spoken before a request: "hey, ask Builder …", "could you tell Wrangler …".
    FILLER = /\A(?:(?:hey|ok|okay|so|um|uh|please|wrangler)\b[,\s]*|(?:can|could|would)\s+you\s+)+/i
    STATUS_WORDS = "What's your status?"
    ASKS_STATUS = /\A(?:for\s+)?(?:a|an|your|its|the)?\s*status(?:\s+(?:update|report))?\z/i
    IS = /what(?:'s|’s|\s+is)/i
    # Natural ways to ask how a session is doing; the capture is the name, then any question of the speaker's own.
    NATURAL = [
      /\A#{IS}\s+(.+?)\s+status\z/i,
      /\A#{IS}\s+(.+?)\s+(?:doing|working\s+on|up\s+to)\z/i,
      /\A(?:#{IS}\s+)?(?:the\s+)?status\s+(?:of|on|for)\s+(.+)\z/i,
      /\Ahow(?:'s|’s|\s+is)\s+(.+?)\s+(?:doing|going)\z/i,
      /\Acheck\s+(?:on|in\s+(?:on|with))\s+(.+)\z/i,
      /\A(?:get|give\s+me)\s+(?:a\s+)?status(?:\s+(?:update|report))?\s+(?:from|on|for)\s+(.+)\z/i,
      /\A(?:go\s+to|open|switch\s+to)\s+(.+?)\s+and\s+ask\s+(?:(?:it|them|him|her)\s+)?(.+)\z/i,
      /\A(.+?)\s+status(?:\s+(?:update|report))?\z/i
    ].freeze

    module_function

    def candidate?(text)
      words = text.to_s.strip.sub(/[.!?]+\z/, "")
      bare = words.sub(FILLER, "")
      bare.match?(AgentAsk::VERB) || [words, bare].any? { |said| NATURAL.any? { |form| said.match?(form) } }
    end

    # [:ask, session, words] for a status question or a filled-in "ask"/"tell" that reaches one live session.
    def route(text, sessions, app)
      bare = text.sub(FILLER, "")
      found = natural(text, sessions, app) || natural(bare, sessions, app)
      return found if found || bare == text

      found = AgentAsk.verb_request(bare, sessions, app)
      found if found&.first == :ask
    end

    # "what's Builder doing", "check on Wrangler", "Builder status": one live session, named in full or unmistakably.
    def natural(text, sessions, app)
      NATURAL.each do |form|
        name, said = text.match(form)&.captures
        next unless name

        row = named(name, sessions, app)
        return [:ask, row, sentence(said.to_s.empty? ? "status" : said)] if row
      end
      nil
    end

    def named(name, sessions, app)
      spoken = name.sub(/['’]s\z/i, "").sub(AgentAsk::EXPLICIT, "").sub(/\Athe\s+/i, "").split
      return if spoken.empty? || spoken.length > AgentAsk::MOST_WORDS

      found = AgentAsk.matches(spoken, sessions)
      return unless found.length == 1

      row = found.first
      partial = AgentAsk.words(row["name"]).join != AgentAsk.words(spoken.join(" ")).join
      row unless spoken.length == 1 && partial && app.call(spoken.first)
    end

    # The words sent: a bare "for a status update" becomes a question the agent can answer.
    def sentence(said)
      said.to_s.strip.match?(ASKS_STATUS) ? STATUS_WORDS : said
    end
  end
end
