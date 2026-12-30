# frozen_string_literal: true

module Wrangle
  # Reads "go to the 2nd tab in Safari", "tab two" and "next tab in Chrome". Also tells a name no app has ("the
  # pricing page") from one that may be an app's.
  module TabPhrase
    WORDS = [%w[one first 1st], %w[two second 2nd], %w[three third 3rd], %w[four fourth 4th], %w[five fifth 5th],
             %w[six sixth 6th], %w[seven seventh 7th], %w[eight eighth 8th]]
            .each.with_index(1).flat_map { |words, number| [*words, number.to_s].map { [_1, number] } }.to_h.freeze
    # Without "to" only for the next and the previous one: "go back one tab" is not the first tab.
    TO = /(?:\s+to|(?=\s+(?:the\s+)?(?:next|previous|prev)\b))/
    GO = /(?:(?:go|switch|change|jump|move)(?:\s+(?:back|over))?#{TO}|open|click(?:\s+on)?)\s+/
    # "Can you go to ..." often arrives without its first word.
    CUT_OFF = /(?:you\s+(?=go|switch|change|jump|move))/
    WHICH = /(?:the\s+)?(?:(?<which>#{WORDS.keys.join("|")}|next|previous|prev|last)\s+tab|
                           tab\s+(?:number\s+)?(?<number>#{WORDS.keys.join("|")}))/x
    CLOSE = /(?<close>close)\s+(?:(?:the|this|that)\s+)?(?:current\s+)?tab/
    PHRASE = /\A(?:please\s+)?(?:#{CUT_OFF}?(?<go>#{GO})?#{WHICH}|#{CLOSE})
              (?:\s+(?:in|on|of)\s+(?:the\s+)?(?<app>.+?)(?:\s+(?:app|browser))?)?\z/x
    # Apps where Command and a digit is a tab. In others it is something else, such as a Finder view.
    TABBED = ["safari", "safari technology preview", "google chrome", "chromium", "firefox", "microsoft edge",
              "brave browser", "arc", "vivaldi", "opera", "orion", "zen", "dia", "ghostty", "iterm", "iterm2",
              "warp", "wezterm", "terminal", "rex"].freeze
    TERMINALS = %w[ghostty iterm iterm2 warp wezterm terminal rex].freeze
    # What people say for apps whose names are longer.
    SHORT = { "chrome" => "Google Chrome", "edge" => "Microsoft Edge", "brave" => "Brave Browser" }.freeze

    # Unquoted words that no app is named by: a quoted name is always taken as said.
    DETERMINER = /\A(?:the(?!\s+unarchiver\z)|that|this|it|these|those|my|your|our|his|her|their|its|an?|
                       next|previous)(?:\s|\z)/ix
    THING = /(?:\A|\s)(?:tabs?|page|(?<!\Agoogle\s)chat|button|window|link|menu|section|field|message|channel|
             conversation|thread|folder|document|article|website|web\s?site|sidebar|dialog|
             (?:search|address|menu|tool|side|tab)\s?bar)\z/ix
    PLACE = /\s(?:in|on)\s+\S/i
    TAB = /\Atab\s/i

    module_function

    # [:next, :previous, :last, :close or a number from 1 to 8, the app or nil], or nil when it is not one of these.
    def read(phrase)
      found = PHRASE.match(phrase.sub(/[.?!]+\z/, "")) or return
      app = found[:app]
      which = which(found) or return
      return [which, nil] unless app

      return if not_an_app?(app)

      full = SHORT.fetch(app, app)
      [which, app] if %i[next previous].include?(which) || tabbed?(full)
    end

    # Elsewhere Command and a digit is something else, and Command-W closes a window.
    def tabbed?(app) = TABBED.include?(SHORT.fetch(app.downcase, app).downcase)

    def shortcut(words, front)
      return Instant::ALSO.fetch(words, words) unless words.match?(/\A(?:refresh|reload)(?: (?:the )?(?:page|tab))?\z/)

      front = front.call if front.respond_to?(:call)
      raise Instant::Never, "Reload needs a browser in front" unless front && browser(front)

      "reload"
    end

    # The browser's own name, or nil for anything else.
    def browser(app)
      full = SHORT.fetch(app.downcase, app)
      full if (TABBED - TERMINALS).include?(full.downcase)
    end

    # "last tab" alone is the previous one, as it always was; "go to the last tab" is the one at the end.
    def which(found)
      return :close if found[:close]

      word = found[:which] || found[:number]
      case word
      when "next" then :next
      when "previous", "prev" then :previous
      when "last" then found[:go] || found[:app] ? :last : :previous
      else WORDS[word]
      end
    end

    def not_an_app?(name) = [DETERMINER, THING, PLACE, TAB].any? { name.match?(_1) }
  end
end
