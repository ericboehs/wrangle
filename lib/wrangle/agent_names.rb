# frozen_string_literal: true

module Wrangle
  # What a spoken name is besides a live agent's: named as one (`explicit?`), a slip of one (`near?`), or an
  # installed app (`app?`).
  module AgentNames
    APP_DIRS = ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                File.join(Dir.home, "Applications")].freeze

    module_function

    # "ask agent Zebra …": named as an agent, so never a plain request.
    def explicit?(text)
      _verb, rest = text.to_s.strip.match(AgentAsk::VERB)&.captures
      rest.to_s.match?(AgentAsk::EXPLICIT)
    end

    # The spoken name is within two letters of a live session's name or one of its words: a slip, not a stranger.
    def near?(name, sessions)
      said = AgentAsk.words(name).join
      return false if said.length < 4

      sessions.any? do |row|
        name_words = AgentAsk.words(row["name"])
        ([name_words.join] + name_words).any? { |word| word.length >= 4 && distance(word, said) <= 2 }
      end
    end

    def distance(one, other)
      row = (0..other.length).to_a
      one.each_char.with_index(1) do |char, i|
        previous = row.dup
        row[0] = i
        other.each_char.with_index(1) do |theirs, j|
          row[j] = [previous[j] + 1, row[j - 1] + 1, previous[j - 1] + (char == theirs ? 0 : 1)].min
        end
      end
      row.last
    end

    def app?(name)
      name.match?(/\A[\p{L}\p{N}]+\z/) && APP_DIRS.any? { |dir| File.exist?(File.join(dir, "#{name}.app")) }
    end
  end
end
