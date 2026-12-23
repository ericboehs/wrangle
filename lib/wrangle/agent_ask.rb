# frozen_string_literal: true

module Wrangle
  # Reads a spoken request to the user's agents: "ask Builder what broke the build", "tell Wrangler to run the
  # tests", "ask my agents who is busy". The name is matched against the live sessions, forgiving case, a part of
  # the name and one small misspelling, and never guessed: no match or several is said, with the candidates.
  # A request that only starts with "ask" or "tell" and names no agent is not one of these (`parse` gives nil).
  module AgentAsk
    VERB = /\A(ask|tell)\s+(.+)\z/im
    EXPLICIT = /\A(?:(?:my|the)\s+)?agent(?:\s+(?:called|named))?\s+/i
    LIST = /\A(?:(?:ask|tell|list|show)\s+(?:me\s+)?(?:all\s+)?(?:of\s+)?(?:my|the)\s+agents|(?:which|what)\s+agents|
            what\s+are\s+(?:all\s+)?my\s+agents|(?:are\s+)?any\s+(?:of\s+)?my\s+agents|my\s+agents)\b(.*)\z/ix
    STATUS = /\A\W*(?:(?:who|which\s+ones?|what|doing|up\s+to|working|busy|running|idle|free)\b.*|
              (?:are|is)\s+(?:you\s+)?(?:running|busy|idle|working|free|there|up|around).*)?\z/ix
    # Never the start of a name: "tell me a joke", "ask the weather".
    NOT_NAMES = %w[a an and are can could did do does for her him how i if is it me my of on our please she so
                   that the them they this to us we what when where which who why will would you your].freeze
    BROADCAST = /\A(?:ask|tell)\s+(?:all\s+)?(?:of\s+)?(?:my|the)\s+agents\b/i
    MOST_WORDS = 4

    module_function

    # Anything worth listing the sessions for. Cheap, so a plain request costs nothing.
    def candidate?(text)
      words = text.to_s.strip
      words.match?(VERB) || words.match?(LIST) || AgentStatus.candidate?(words)
    end

    def list?(text) = text.to_s.strip.match?(LIST)

    # nil (not for an agent), [:list], [:broadcast], [:ask, session, words] or [:unclear, message].
    # `app` says whether a single word is an installed app: "tell Safari to …" with only part of a session's name
    # is for Safari, not for "Safari Notes". The whole name ("tell Safari Notes to …") still reaches the session.
    def parse(text, sessions, app: AgentNames.method(:app?))
      text = text.to_s.strip.sub(/[.!?]+\z/, "")
      if (rest = text[LIST, 1])
        return [:list] if rest.match?(STATUS)

        # "show me the agents tab" is a request for the app in front; only "ask my agents to …" is for them all.
        return text.match?(BROADCAST) ? [:broadcast] : nil
      end

      verb_request(text, sessions, app) || AgentStatus.route(text, sessions, app)
    end

    def verb_request(text, sessions, app)
      verb, rest = text.match(VERB)&.captures
      return unless verb

      explicit = rest.match?(EXPLICIT)
      addressed(verb.downcase, rest.sub(EXPLICIT, "").sub(/\Athe\s+/i, ""), sessions, explicit, app)
    end

    # The name in a request shaped like one to an agent ("ask Builder …", "tell the agent Zed to …"), else nil.
    # Speech writes a name capitalized, so "ask the weather …" is not one. "tell Safari to …" is a command for an
    # app, not words for an agent, so a "to" after the name leaves the request alone.
    def addressee(text)
      _verb, rest = text.to_s.strip.match(VERB)&.captures
      return unless rest

      explicit = rest.match?(EXPLICIT)
      words = rest.sub(EXPLICIT, "").sub(/\Athe\s+/i, "").split
      name = words.first.to_s.sub(/[,:;.!?]+\z/, "")
      return if words.length < 2 || name.empty? || NOT_NAMES.include?(name.downcase)
      return if !explicit && words[1].casecmp?("to")

      name if explicit || name.match?(/\A\p{Lu}/)
    end

    # "tell Safari to …" when Safari is an installed app and only part of a session's name: for the app.
    def app_command?(verb, spoken, rest, row, app)
      verb == "tell" && spoken.length == 1 && rest.first&.match?(/\Ato\z/i) &&
        words(row["name"]).join != words(spoken.first).join && app.call(spoken.first.sub(/[,:;.!?]+\z/, ""))
    end

    def addressed(verb, rest, sessions, explicit, app = ->(_) { false })
      words = rest.split
      [MOST_WORDS, words.length - 1].min.downto(1) do |count|
        spoken = words.first(count)
        found = matches(spoken, sessions)
        next if found.empty?
        return unclear(spoken.join(" "), found, "could be") if found.length > 1

        said = words.drop(count)
        return nil if !explicit && app_command?(verb, spoken, said, found.first, app)

        said = said.drop(1) if verb == "tell" && said.first&.match?(/\A(?:to|that)\z/i)
        return said.empty? ? nil : [:ask, found.first, AgentStatus.sentence(said.join(" ").sub(/\A[,:;]\s*/, ""))]
      end
      return unless explicit

      unclear(words.first(2).join(" "), sessions, "is not a live agent")
    end

    def unclear(spoken, candidates, problem)
      names = candidates.map { |row| row["name"] }.uniq
      listed = names.empty? ? "No agents are running." : "Agents: #{names.first(6).join(", ")}"
      [:unclear, "“#{spoken.sub(/[,:;]\z/, "")}” #{problem} #{"one of these" if problem == "could be"}".strip +
        "\n#{listed}#{"; say the full name" if problem == "could be"}"]
    end

    # The best kind of match only: the whole name, then a run of its words, then either with one letter wrong.
    def matches(spoken, sessions)
      said = words(spoken.join(" "))
      return [] if said.empty? || NOT_NAMES.include?(said.first)

      tiers(said).each do |tier|
        found = sessions.select { |row| tier.call(words(row["name"])) }.uniq { |row| row["pid"] }
        return found unless found.empty?
      end
      []
    end

    def tiers(said)
      joined = said.join
      [->(name) { name.join == joined },
       ->(name) { runs(name, said.length).any? { |run| run.join == joined } },
       ->(name) { joined.length >= 4 && runs(name, said.length).any? { |run| close?(run.join, joined) } }]
    end

    def words(text) = text.to_s.downcase.gsub(/[^\p{L}\p{N}]+/, " ").split

    # Runs of the name's words, as long as what was said or one word longer or shorter (speech joins and splits).
    def runs(name, length)
      ([length - 1, 1].max..(length + 1)).flat_map { |size| name.each_cons(size).to_a }
    end

    # At most one letter added, dropped, changed or two swapped.
    def close?(one, other)
      return one == other if [one, other].any? { |word| word.length < 4 }
      return false if (one.length - other.length).abs > 1

      one_edit?(one, other)
    end

    def one_edit?(one, other)
      return one_edit?(other, one) if one.length < other.length
      return dropped_one?(one, other) if one.length > other.length

      wrong = (0...one.length).reject { |i| one[i] == other[i] }
      wrong.length <= 1 || (wrong.length == 2 && wrong.last == wrong.first + 1 &&
                            one[wrong.first] == other[wrong.last] && one[wrong.last] == other[wrong.first])
    end

    def dropped_one?(longer, shorter)
      at = (0...shorter.length).find { |i| longer[i] != shorter[i] } || shorter.length
      longer[0...at] + longer[(at + 1)..] == shorter
    end
  end
end
