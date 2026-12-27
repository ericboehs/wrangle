# frozen_string_literal: true

module Wrangle
  # Only a short search on a subject the user named may take an unsaid query out of the Mac.
  module AgentSearch
    SEARCH = %r{\Ahttps://(?:(?:www\.google|google|www\.bing)\.com/search|duckduckgo\.com/)\?q=([^&#]+)\z}
    LOOKUP = /(?:\A|[,.;:!?]\s*|\b(?:please|you|then|and|actually|instead|alright|right|okay|ok|now|just|so|to)\s+)(?:look\ up|search|google|find\ (?:online|out))\b|
              \bon\ the\ (?:internet|web)\b/ix
    FILLER = %w[the and for about how what when where why who did does was are have can could would you me please
                this that these those their they them its then into type write notes note here look search google
                find out online internet web name got get some information tell show].freeze

    def requested_search?(url)
      raw = SEARCH.match(url)&.[](1) or return false
      query = URI.decode_www_form_component(raw)
      return false unless query.valid_encoding? && query.size <= 120 && query.match?(/\A[\p{L}\d '’-]+\??\z/)
      return false if query.match?(/\d{6}|\b(?:dot|localhost|password|passcode|pin|otp|verification code)\b/i)
      return false if sensitive?(query)

      words = query.downcase.scan(/\b\p{L}{3,}\b/) - FILLER
      @spoken.lines.any? do |line|
        line.match?(LOOKUP) && !line.match?(/\b(?:not|never|don['’]?t)\b/i) &&
          words.intersect?(line.downcase.scan(/\b\p{L}+\b/))
      end
    rescue ArgumentError
      false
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
