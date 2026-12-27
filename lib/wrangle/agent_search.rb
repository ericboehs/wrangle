# frozen_string_literal: true

module Wrangle
  # Only a short search on a subject the user named may take an unsaid query out of the Mac.
  module AgentSearch
    SEARCH = %r{\Ahttps://(?:(?:www\.google|google|www\.bing)\.com/search|duckduckgo\.com/)\?q=([^&#]+)\z}
    LOOKUP = /(?:\A|[,.;:!?]\s*|\b(?:please|you|then|and|actually|instead|alright|right|okay|ok|now|just|so|to)\s+)
              (?:look\s+up|search|google|find\s+(?:online|out))\b|\bon\s+the\s+(?:internet|web)\b/ix
    # His own things, or this page, are no web search unless he says so.
    WEB = /\b(?:online|web|internet|google)\b/i
    OWN = /\b(?:search|look\s+up|find\s+out)\b.*\b(?:my|this|page|document|notes?|e?-?mails?|messages?|files?|app)\b/i
    NEGATED = /\b(?:not|never|without|stop|cancel|no\s+need|never\s*mind|don['’]?t)\b|\A\W*no\b/i
    OTHER = /\b(?:instead|actually|rather)\b/i
    FILLER = %w[the and for about how what when where why who did does was are have can could would you me please
                this that these those their they them its then into type write notes note here look search google
                find out online internet web name got get some information tell show].freeze

    def requested_search?(url)
      raw = SEARCH.match(url)&.[](1) or return false
      query = URI.decode_www_form_component(raw)
      return false unless query.valid_encoding? && query.size <= 120 && query.match?(/\A[\p{L}\d '’-]+\??\z/)
      return false if query.match?(/\b(?:dot|localhost|passwords?|passcodes?|pin|otp|verification code)\b/i)
      return false if sensitive?(query) || unsaid_digits?(query)

      words = query.downcase.scan(/\b\p{L}{3,}\b/) - FILLER
      line = lookup_line
      !line.nil? && words.intersect?(line.downcase.scan(/\b\p{L}+\b/))
    rescue ArgumentError
      false
    end

    # The last word on looking something up: a later "don't" or "write a poem instead" takes it back.
    def lookup_line
      line = @spoken.lines.reverse.find { |words| [LOOKUP, NEGATED, OTHER].any? { words.match?(_1) } } or return
      line if line.match?(LOOKUP) && !line.match?(NEGATED) && (line.match?(WEB) || !line.match?(OWN))
    end

    # A one-time code, however it is spaced.
    def unsaid_digits?(query)
      query.scan(/\d(?:[ '’-]?\d){4,}/).any? { |code| !@spoken.gsub(/\D/, "").include?(code.gsub(/\D/, "")) } ||
        query.match?(/\d(?:[ '’-]?\d){5,}/)
    end

    def allow_search?(url)
      return false unless requested_search?(url) && @searches < 3

      @searches += 1
      true
    end

    # Include formatted card numbers and even the start of a private key.
    def sensitive?(text)
      text.match?(/(?<!\d)(?:\d[-.\p{Zs}]?){12,18}\d(?!\d)|-----BEGIN [A-Z ]*PRIVATE KEY/i) || Secrets.find(text).any?
    end
  end
end
