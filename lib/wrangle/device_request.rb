# frozen_string_literal: true

require "json"

module Wrangle
  # Only nil belongs to the usual planner. Match the edges, not mentions in searches, labels or dictation.
  class DeviceRequest < Data.define(:device, :request, :action)
    # Its own number: 7, 9 and 10 of the Mac tool say that a step was not found, not confirmed or not clear.
    EXIT = 12
    GAP = /(?:\s*,\s*|\s+)/
    IPHONE = /i[\s‐‑-]*phone/i
    MINI = /#{IPHONE}#{GAP}(?:13#{GAP})?mini(?!['’]s)/i
    MODEL = /(?:\d+\w*|se|x[rs]?|air|plus|pro|max|fold|mini)(?:\s+(?:pro|max|plus|mini))*/i
    NAME = /(?:(?:my|the)#{GAP}|(?=i))(?:(?<mini>#{MINI})|(?<other>i[\s‐‑-]*pad(?:\s+#{MODEL})?|#{IPHONE}\s+#{MODEL})|
            (?:#{IPHONE}|phone)(?:#{GAP}(?:many|mini['’]s))?|mini)(?=\z|[\s,.:;!?])/ix
    ITEM = /(?:page|tab|window|screen\s+protector|bill|case|app\s+store\s+page|folder|file|document|
             icon|link|button|label|manual|reviews?|mirroring|player|section|website|menu|list|field|
             number|settings|cart)\b/ix
    PREFIX = /\A(?:on\s+|(?=i))#{NAME}/i
    AGREED = /\Aon\s+my\s+#{MINI}/i
    POLITE = /(?:#{GAP}(?:please|(?:right\s+)?now|for\s+me))*/i
    ENDING = /#{GAP}(?<preposition>on|in|to)\s+#{NAME}#{POLITE}\z/i
    SWITCH = /\A(?:use|switch\s+to|go\s+to)\s+#{NAME}(?:#{POLITE}\z|#{GAP}(?:and(?:\s+then)?|to|then)\s+)/i
    MAC_VERB = /(?:open|close|click|double|right|tap|press|hit|type|hide|launch|scroll|go|switch|
                 play|pause|stop|search|find)\b/ix
    MAC_PREFIX = /\Aon\s+(?:my|the)\s+mac(?:\s*,\s*|\s+(?=#{MAC_VERB}))/i
    MAC_MODEL = /\Aon\s+(?:my|the)\s+mac(?:book|\s+mini|\s+studio)\b/i
    INTRO = /\A(?:(?:and|then|also|yes|no|actually|wait|but|i\s+mean|sorry)#{GAP})+/i
    MAC = /\A(?:use|back\s+to|switch\s+to)\s+(?:my|the)\s+mac(?:,?\s+please)?\z/i
    SCREEN = /what(?:['’]s|\s+is)/i
    DICTATION = /\A(?:type|write|say)\b/i
    MESSAGE = /\A(?:tell|reply|email|message|draft|enter|dictate)\b/i
    DESTINATION = /\Atype\s+.+?\s+into\s+\S/i
    NAMED_ITEM = /\A(?:(?:double|right)[-\s])?(?:open|close|click|tap|press|find|show|rename)
                  (?:\s+(?:(?:the|a|my)\s+#{ITEM}|(?:(?:the|a|my)\s+)?#{ITEM}\s+(?:called|named|titled)))?\z/ix
    ABOUT = /\A(?:look\s+up|google|find\s+.+\s+for|tell\s+me\s+about|buy|compare|
              (?:search\s+for\s+)?(?:how|what|where|when|why|which|who))\b/ix
    STATEMENT = /\A(?:i|we|you|he|she|it|that|this|they|the|my|an?)\b/i
    SEARCH = /\Asearch\s+for\b/i

    def self.read(text)
      text = text.to_s.dup.force_encoding(Encoding::UTF_8)
      return unless text.valid_encoding? && text.match?(/phone|pad|mac|mini/i)

      # A later address vetoes the entire transcript, but not punctuation inside quoted text.
      sentences = Spoken.outside_quotes(text) { |part| part.gsub(/[.!?;]+\s+/, "\0") }
      mac = nil
      sentences.split("\0").each do |part|
        words = start(part).sub(/[.,!?;]+\z/, "").strip
        target = sentence(words)
        return target if target && target.device != :mac

        mac ||= target
        break if words.match?(/\b(?:type|write|say)\b/i) && last_clause(words).match?(DICTATION)
      end
      mac
    end

    def self.start(text) = text.strip.sub(Spoken::LEAD_IN, "").sub(INTRO, "").sub(Spoken::LEAD_IN, "")

    def self.sentence(words)
      return new(:mac, "", :switch) if words.match?(MAC)

      found = words.match(SWITCH)
      if found && (named?(found) || !words.match?(/\Ago\b/i))
        return named(found, found.post_match, found.post_match.empty? ? :switch : :prefix)
      end

      found = words.match(PREFIX)
      if found && (words.match?(AGREED) || !found.post_match.match?(/\A\s+#{ITEM}/))
        return named(found, found.post_match.sub(/\A[\s,.:;!?]+/, ""), :prefix)
      end

      ending(words)
    end

    def self.ending(words)
      found = words.match(ENDING)
      return unless found && named?(found)

      before = found.pre_match.strip
      phrase = last_clause(before)
      return if mention?(phrase, found[:preposition]) || (!found[:mini] && phrase.match?(MESSAGE))

      action = phrase.match?(SEARCH) ? :clarify : :suffix
      named(found, before.sub(/(\A|#{RequestSplit::SEPARATOR})#{SCREEN}\z/i, '\1read the screen'), action)
    end

    # "Click Send to iPhone" and "go to iPhone" are about labels and pages, not "my iPhone" or the mini.
    def self.named?(found) = found[:mini] || found[0].match?(/\b(?:my|the)\b/i)

    def self.named(found, request, action)
      device = if found[:mini] then :mini
               elsif found[:other] then :other
               else :ambiguous
               end
      new(device, request, action)
    end

    def self.last_clause(text)
      RequestSplit.parts(text.gsub(Spoken::QUOTE, "quoted")).last.strip.sub(/,?\s+please\z/i, "")
    end

    # A final address is a target by default, unless the device is part of the words or the label.
    def self.mention?(phrase, preposition)
      return false if phrase.match?(/\A#{SCREEN}\z/i) || phrase.match?(DESTINATION)
      return true if preposition.casecmp?("to") && phrase.match?(/\A(?:scroll|go\s+back)\z/i)
      return true if phrase.match?(/["“”]/) || phrase.match?(DICTATION) || phrase.match?(NAMED_ITEM)

      phrase.match?(ABOUT) || phrase.match?(STATEMENT) || phrase.match?(/\A(?:turn|scroll\s+to)\z/i)
    end

    REFUSALS = { mac: "Using this Mac.", ambiguous: 'Say "on my iPhone mini".',
                 other: "Only the iPhone mini can be used." }.freeze

    def message
      return %(Say "On my iPhone mini, #{request.sub(/\AS/, "s")}".) if action == :clarify && device == :mini

      REFUSALS.fetch(device) { unavailable }
    end

    # The future phone handler gets this DeviceRequest, never the original transcript or a Mac plan.
    # Previews and corrections must remain refusal-only, even when a handler is connected.
    def unavailable = "Wrangle can’t use the iPhone mini yet."

    # Private Voice preflight. An empty prefix holds the next sentence, including for a refused device.
    def self.voice(text, prefix = nil)
      words = start(text)
      mac = words.match(MAC_PREFIX)
      request = mac ? mac.post_match : text
      target = read(request)
      if !target && (mac || words.match?(MAC_MODEL))
        puts JSON.generate(message: REFUSALS[:mac], waiting: false, mac: true, request:)
        return EXIT
      end
      target ||= read("#{prefix}, #{text}") if prefix
      return 0 unless target

      waiting = target.action == :prefix && Spoken.filler?(target.request.gsub(/\bplease\b/i, " "))
      puts JSON.generate(message: target.message, waiting:, mac: target.device == :mac)
      EXIT
    end
  end
end
