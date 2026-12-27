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
    NAME = /(?:my|the)\s+(?:(?<mini>#{MINI})|(?<other>i[\s‐‑-]*pad(?:\s+#{MODEL})?|#{IPHONE}\s+#{MODEL})|
            (?:#{IPHONE}|phone)(?:#{GAP}(?:many|mini['’]s))?)(?=\z|[\s,.:;!?])/ix
    PREFIX = /\Aon\s+#{NAME}[\s,.:;!?]*/i
    ENDING = /(?:,?\s+)on\s+#{NAME}(?:,?\s+please)?\z/i
    SWITCH = /\A(?:use|switch\s+to)\s+#{NAME}(?:,?\s+please)?\z/i
    MAC = /\A(?:use|back\s+to|switch\s+to)\s+(?:my|the)\s+mac(?:,?\s+please)?\z/i
    SCREEN = /what(?:['’]s|\s+is)/i
    NAMED_ITEM = /\A(?:open|click|tap|press)\s+(?:(?:the|a|my)\s+)?
                  (?:file|tab|window|page|folder)\s+(?:called|named|titled)\z/ix
    PHRASE = /\A(?:(?:open|tap|click|press|scroll\s+to)\s+\S.*|scroll\s+(?:up|down)|go\s+(?:back|home)|
              type\s+\S.*?\s+into\s+\S.*|read\s+the\s+screen|#{SCREEN})\z/ix

    def self.read(text)
      text = text.to_s.dup.force_encoding(Encoding::UTF_8)
      return unless text.valid_encoding? && text.match?(/phone|pad|mac/i)

      words = text.strip.sub(Spoken::LEAD_IN, "").sub(/[.,!?;]+\z/, "").strip
      return new(:mac, "", :switch) if words.match?(MAC)

      found = words.match(SWITCH)
      return named(found, "", :switch) if found

      found = words.match(PREFIX)
      return named(found, found.post_match, :prefix) if found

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
      target = read(text)
      target ||= read("#{prefix}, #{text}") if prefix
      return 0 unless target

      waiting = target.action == :prefix && target.request.empty?
      puts JSON.generate(message: target.message, waiting:, mac: target.device == :mac)
      EXIT
    end
  end
end
