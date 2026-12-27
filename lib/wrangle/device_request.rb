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
    ITEM = /\A\s+(?:page|tab|window|screen\s+protector|bill|case|app\s+store\s+page|folder|file|document|
                   icon|link|button|label|manual|reviews?|mirroring)\b/ix
    PREFIX = /\A(?:on\s+|(?=i))#{NAME}/i
    ENDING = /(?:,?\s+)on\s+#{NAME}(?:,?\s+please)?\z/i
    SWITCH = /\A(?:use|switch\s+to)\s+#{NAME}(?:(?:,?\s+please)?\z|#{GAP}(?:and(?:\s+then)?|to|then)\s+)/i
    MAC_PREFIX = /\Aon\s+(?:my|the)\s+mac(?:\s+mini)?#{GAP}/i
    INTRO = /\A(?:(?:and|then|also|yes|no|actually)#{GAP})+/i
    MAC = /\A(?:use|back\s+to|switch\s+to)\s+(?:my|the)\s+mac(?:,?\s+please)?\z/i
    SCREEN = /what(?:['’]s|\s+is)/i
    NAMED_ITEM = /\A(?:open|click|tap|press)\s+(?:(?:the|a|my)\s+)?
                  (?:file|tab|window|page|folder)\s+(?:called|named|titled)\z/ix
    PHRASE = /\A(?:(?:open|tap|click|press|scroll\s+to)\s+\S.*|scroll\s+(?:up|down)|go\s+(?:back|home)|
              type\s+\S.*?\s+into\s+\S.*|read\s+the\s+screen|#{SCREEN}|(?:pause|play)\s+it|
              take\s+a\s+screenshot|put\s+this(?:\s+.+)?)\z/ix

    def self.read(text)
      text = text.to_s.dup.force_encoding(Encoding::UTF_8)
      return unless text.valid_encoding? && text.match?(/phone|pad|mac|mini/i)

      # A later address vetoes the entire transcript, but not punctuation inside quoted text.
      sentences = Spoken.outside_quotes(text) { |part| part.gsub(/[.!?;]+\s+/, "\0") }
      targets = sentences.split("\0").filter_map { |part| sentence(part) }
      targets.find { |target| target.device != :mac } || targets.first
    end

    def self.sentence(text)
      words = text.strip.sub(Spoken::LEAD_IN, "").sub(INTRO, "").sub(Spoken::LEAD_IN, "").sub(/[.,!?;]+\z/, "").strip
      return new(:mac, "", :switch) if words.match?(MAC)

      found = words.match(SWITCH)
      return named(found, found.post_match, found.post_match.empty? ? :switch : :prefix) if found

      found = words.match(PREFIX)
      return named(found, found.post_match.sub(/\A[\s,.:;!?]+/, ""), :prefix) if found && !found.post_match.match?(ITEM)

      found = words.match(ENDING) or return
      before = found.pre_match.strip
      return unless whole?(before)

      named(found, before.sub(/(\A|#{RequestSplit::SEPARATOR})#{SCREEN}\z/i, '\1read the screen'), :suffix)
    end

    def self.named(found, request, action)
      device = if found[:mini] then :mini
               elsif found[:other] then :other
               else :ambiguous
               end
      new(device, request, action)
    end

    def self.whole?(text)
      masked = text.gsub(Spoken::QUOTE, "quoted")
      return false if masked.match?(/["“”]/)

      RequestSplit.parts(masked).all? do |part|
        phrase = part.strip.sub(/,?\s+please\z/i, "")
        phrase.match?(PHRASE) && !phrase.match?(NAMED_ITEM)
      end
    end

    REFUSALS = { mac: "Using this Mac.", ambiguous: 'Say "on my iPhone mini".',
                 other: "Only the iPhone mini can be used." }.freeze

    def message = REFUSALS.fetch(device) { unavailable }

    # The future phone handler gets this DeviceRequest, never the original transcript or a Mac plan.
    # Previews and corrections must remain refusal-only, even when a handler is connected.
    def unavailable = "Wrangle can’t use the iPhone mini yet."

    # Private Voice preflight. An empty prefix holds the next sentence, including for a refused device.
    def self.voice(text, prefix = nil)
      mac = text.strip.match(MAC_PREFIX)
      target = read(mac ? mac.post_match : text)
      if mac && !target
        puts JSON.generate(message: REFUSALS[:mac], waiting: false, mac: true, request: mac.post_match)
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
