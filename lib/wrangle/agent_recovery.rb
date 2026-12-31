# frozen_string_literal: true

module Wrangle
  # A once-only exception for the selection at the start of the request. No name supplied by
  # the model, the screen or a recording can authorize it, and it never covers a dialog button.
  module AgentRecovery
    NOTE = ["Edit", "Delete Note"].freeze
    NOTE_PATHS = [NOTE, ["Delete"], ["Delete Note"]].freeze
    FILE = ["File", "Move to Trash"].freeze
    LEAD = /\A(?:please )?/i
    ENDING = /(?: (?:and|then) empty the trash)?[.!]?\z/i
    NOTE_WORDS = /#{LEAD}delete (?:this|that|the) note(?:\s+(?:about|called|named|titled|with|for)\s+(.+?))?#{ENDING}/i
    NOTE_NAMED = /#{LEAD}delete (?:the\s+)?(.+?)\s+note#{ENDING}/i
    FILE_WORDS = /#{LEAD}(?:delete (?:this|that|the) file|move (?:this|that|the) file to (?:the )?trash)#{ENDING}/i
    SMALL = %w[the a an about called named titled with for note this that].freeze

    def self.path(bundle, spoken)
      case bundle.to_s.downcase
      when "com.apple.notes" then NOTE if note_words(spoken)
      when "com.apple.finder" then FILE if spoken.strip.match?(FILE_WORDS)
      end
    end

    # The words of the note's name when the request names it ("the garden note", "the note about the garden").
    def self.note_words(spoken)
      text = spoken.to_s.strip
      if (m = text.match(NOTE_WORDS))
        return [] if m[1].nil?

        return words(m[1])
      end
      if (m = text.match(NOTE_NAMED))
        return words(m[1])
      end

      nil
    end

    def self.words(text)
      text.to_s.unicode_normalize(:nfkc).downcase.scan(/[[:alnum:]]+/).reject { SMALL.include?(_1) }
    end

    # This runs before the first prompt goes to the model. Only an opaque selection token comes back,
    # with the title words (if any) that must still be on the selected note at the press.
    def self.capture(front, spoken)
      return unless path(front[1], spoken)

      words = note_words(spoken) if front[1].to_s.casecmp?("com.apple.notes")
      args = ["this-mac", "--recovery-target"]
      args << words.join(" ") if words&.any?
      output, status = Open3.capture2(VncTool.binary, *args)
      token = output.strip
      return unless status.success? && token.match?(/\A[0-9a-f]{64}\z/)

      words&.any? ? "#{token}\t#{words.join(" ")}" : token
    rescue SystemCallError
      nil
    end

    private

    # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
    def recovery_for(step, bundle)
      return unless @asks && @run&.recovery && !@run.replay? && !@selected
      return unless @run.said == @spoken
      return unless AgentRecovery.path(bundle, @spoken)

      if bundle.to_s.casecmp?("com.apple.notes")
        case step["action"]
        when "choose"
          @run.recovery if NOTE_PATHS.include?([step["menu"], step["says"]])
        when "click"
          @run.recovery if delete_click?(step)
        end
      elsif bundle.to_s.casecmp?("com.apple.finder")
        @run.recovery if step["action"] == "choose" && [step["menu"], step["says"]] == FILE
      end
    end

    # rubocop:enable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity

    def delete_click?(step)
      step["says"].to_s.casecmp?("Delete") && step["number"].nil? &&
        step["count"].to_i <= 1 && step["button"].to_s != "right"
    end
  end
end
