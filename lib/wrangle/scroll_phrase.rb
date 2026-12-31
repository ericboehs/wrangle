# frozen_string_literal: true

module Wrangle
  # Reads "scroll down", "scroll up just a little bit", "scroll way down", "scroll down half a page" and "scroll to the
  # top" into a wheel step. "by" is a share of the front window's height; a plain scroll has none, and whoever turns
  # the wheel uses PLAIN (WheelMove.plain on the Mac).
  module ScrollPhrase
    PLAIN = 2 / 3r
    LITTLE = 0.2
    LOT = 2
    MOST = 10 # screens in one step
    NUMBERS = { "a" => 1, "another" => 1, "a couple of" => 2, "a couple" => 2, "a few" => 3 }
              .merge(%w[one two three four five six seven eight nine ten]
              .each_with_index.to_h { |word, index| [word, index + 1] }).freeze

    PAGE = /(?:the|this) (?:page|window|screen)/
    JUST = /(?:just|only|by|for|about|maybe)/i
    MORE = /(?:more|further|farther)/i
    ENDS = /\A(?:#{JUST}\ )*scroll(?:\ (?:back|up|down|right|all\ the\ way))*\ to\ (?:the\ )?(?:very\ )?
            (?<end>top|bottom|end)(?:\ of\ #{PAGE})?\z/x
    # The amount may stand before "scroll", before "down" or after it: "slightly scroll up", "scroll a bit down".
    MOVE = /\A(?:(?<first>.+?)\ )?scroll(?:\ #{PAGE})?(?:\ (?<before>.+?))??(?:\ back)?\ (?<way>up|down)
            (?:\ #{PAGE})?(?:\ (?<after>.+))?\z/x
    A_LITTLE = /(?:(?:a\ )?(?:(?:tiny|wee|small|little|teeny)\ )*(?:little|bit|tad|touch|smidge|smidgen)|slightly)
                (?:\ #{MORE})?/ix
    A_LOT = /(?:(?:quite )?a (?:whole )?(?:lot|ton)|lots|(?:a (?:long|good) )?way|(?:really )?far|much)(?: #{MORE})?/i
    COUNT = /#{NUMBERS.keys.join("|")}|\d{1,2}/i
    PAGES = /(?:(?<half>(?:a\ |another\ )?half(?:\ of)?(?:\ (?:an?|the))?)|(?<count>#{COUNT}))
             (?:\ more)?(?:\ (?:full|whole))?\ (?:pages?|screens?|windows?|screenfuls?)(?:\ #{MORE})?/ix
    AMOUNT = /(?:#{JUST} )*(?:#{A_LITTLE}|#{A_LOT}|#{PAGES}|#{MORE})/
    # "Scroll up, just a little bit": a recognizer's comma, not a second request.
    PAUSE = /(?<scroll>(?:\A|,|\b(?:then|and)\b)\s*scroll\ (?:up|down))[,.…]+\s+
             (?=#{AMOUNT}[.!?]*\s*(?:\z|,|\b(?:then|and)\b))/ix

    module_function

    # A whole scroll and a possible destination. The caller checks that it really plans as an app.
    def in_app(parts)
      if parts.one?
        phrase = parts.first.delete_suffix(".")
        scroll, app = phrase.match(/\A(scroll .+?) in (.+)\z/i)&.captures
        app, scroll = phrase.match(/\Ain (.+?) (scroll .+)\z/i)&.captures unless app
      elsif parts.size == 2
        app = parts.first[/\Ain (.+)\z/i, 1]
        scroll = parts.last.delete_suffix(".")
      end
      return unless app && step(scroll.downcase)
      return if app.match?(/\A(?:case|there|here|(?:\d+|a|an|one|two|five|ten) (?:seconds?|minutes?|hours?|days?))\z/i)

      ["open #{app}", scroll] if yield(app)
    end

    # A step, or nil when it is not a scroll or its amount is not one of these. phrase: lower case.
    def step(phrase)
      return wheel("down") if phrase.match?(/\Ascroll the (?:tab|page|window)\z/)
      if (found = phrase.match(ENDS))
        return wheel(found[:end] == "top" ? "top" : "bottom")
      end

      found = phrase.match(MOVE) or return
      said = [found[:first], found[:before], found[:after]].compact
      said = said.map { _1.gsub(/\b#{JUST}\b/, "").squeeze(" ").strip }.reject(&:empty?)
      return wheel(found[:way]) if said.empty?

      amount(said.first, found[:way]) if said.one?
    end

    def amount(said, way)
      case said
      when "all the way" then wheel(way == "up" ? "top" : "bottom")
      when "again", /\A#{MORE}\z/ then wheel(way)
      when /\A#{A_LITTLE}\z/ then wheel(way, LITTLE)
      when /\A#{A_LOT}\z/ then wheel(way, LOT)
      when /\A#{PAGES}\z/ then pages(way, Regexp.last_match)
      end
    end

    def pages(way, found)
      return wheel(way, 0.5) if found[:half]

      count = NUMBERS[found[:count]] || found[:count].to_i
      wheel(way, count) if count.between?(1, MOST)
    end

    def wheel(way, share = nil) = { "action" => "wheel", "to" => way, "by" => share }.compact

    # The step in words, as the panel and the agent's guard say it. The same as in the Mac app's Voice.swift.
    def words(step)
      return "Scroll to the #{step["to"]}" if %w[top bottom].include?(step["to"])

      "Scroll #{step["to"]}#{{ nil => "", LITTLE => " a little", 0.5 => " half a page", 1 => " one page" }
                             .fetch(step["by"]) { " #{_1} pages" }}"
    end

    # For a wheel that only turns in notches: `plain` of them are a plain scroll.
    def notches(step, plain) = [(plain * (step["by"] || PLAIN) / PLAIN).round, 1].max
  end
end
