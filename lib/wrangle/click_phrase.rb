# frozen_string_literal: true

require_relative "select_phrase"

module Wrangle
  # Which control a plain "click ..." means. Part of Instant.
  module ClickPhrase
    # 'click the second "Add to cart"': one of several places that say it, counted from the top.
    WHICH = /\A(?:the\s+)?(?<number>#{(SelectPhrase::NUMBERS.keys - ["only"]).join("|")}|[1-9]\d{0,2}(?:st|nd|rd|th))\s+
             (?<says>"[^"]+"|“[^”]+”)\z/ix
    # 'click "Edit" for "Rose"': the one of several that belongs to the card or row with those words.
    NEAR = /\A(?:the\s+)?(?<says>"[^"]+"|“[^”]+”)\s+(?:button\s+|link\s+)?
            (?:for|next\s+to|beside|near|of|under|below|above|with|in)\s+
            (?<near>"[^"]+"|“[^”]+”)\z/ix
    # A target told by what it is like or where it stands, which takes eyes: "the one with the M6 chip in the title",
    # "the second Add to cart", "the top result". Speech writes names with capitals, so "The Last Kingdom", "First
    # Name" and "The One Show" stay labels.
    THING = "(?:ones?|results?|links?|buttons?|items?|options?|entry|entries|rows?|pictures?|images?|photos?|videos?|" \
            "titles?|products?|articles?|stor(?:y|ies)|posts?|messages?|emails?|tabs?|icons?|box|field|checkbox)"
    ORDINAL = "(?:first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|last|\\d+(?:st|nd|rd|th))"
    DESCRIBES = [
      /\A(?:the|this|that)\s+ones?\z/,
      /\A(?:the|this|that|an?|any)\s+(?:\S+\s+){0,2}?#{THING}\s+
         (?:with|without|that|which|whose|who|where|saying|says|called|named|containing|showing|about|from|for|by|
            in|on|at|under|below|above|next\s+to|beside|near)\s/x,
      /\Athe\s+(?:very\s+)?#{ORDINAL}\s/,
      /\Athe\s+(?:top|bottom|upper|lower|topmost)\s+(?:\S+\s+)?#{THING}\z/,
      /\A(?:#{ORDINAL}|top|bottom)\s+(?:one|result|link|button)\z/
    ].freeze

    private

    def clicked(part)
      verb, target = part.match(/\A((?:double |right )?click)\s+(?:on\s+)?(.+)\z/i)&.captures
      return unless verb

      # Speech ends a sentence with a full stop; one inside quotes, or an ellipsis, belongs to the name.
      step = click_target(target.sub(/(?<!\.)\.\z/, "")) or return
      [{ "action" => "click", **step, **Instant::CLICKS.fetch(verb.downcase), "wait" => 0.2 }]
    end

    def click_target(target)
      if !(@here && @linux) && (which = target.match(WHICH))
        step = { "says" => unquote(which[:says]), "number" => SelectPhrase.number(which[:number]) }
      elsif @here && @mac && (near = target.match(NEAR))
        step = { "says" => unquote(near[:says]), "near" => unquote(near[:near]) }
      else
        step = { "says" => unquote(target) }
        describes!(target) unless step["says"].empty?
      end
      step unless step["says"].empty?
    end

    def describes!(target)
      return if target.match?(Instant::QUOTED) || DESCRIBES.none? { target.sub(/\AThe\b/, "the").match?(_1) }

      raise Instant::Describes,
            "#{target.inspect} describes what to click, which takes eyes; give the exact words in quotes, such as " \
            "click \"Save\" or, when several places say it, click the second \"Save\""
    end
  end
end
