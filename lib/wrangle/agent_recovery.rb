# frozen_string_literal: true

module Wrangle
  # A once-only exception for the selection at the start of the request. No name supplied by
  # the model, the screen or a recording can authorize it, and it never covers a dialog button.
  module AgentRecovery
    NOTE = ["Edit", "Delete Note"].freeze
    FILE = ["File", "Move to Trash"].freeze
    LEAD = /\A(?:please )?/i
    ENDING = /(?: (?:and|then) empty the trash)?[.!]?\z/i
    NOTE_WORDS = /#{LEAD}delete (?:this|that|the) note#{ENDING}/i
    FILE_WORDS = /#{LEAD}(?:delete (?:this|that|the) file|move (?:this|that|the) file to (?:the )?trash)#{ENDING}/i

    def self.path(bundle, spoken)
      case bundle.to_s.downcase
      when "com.apple.notes" then NOTE if spoken.strip.match?(NOTE_WORDS)
      when "com.apple.finder" then FILE if spoken.strip.match?(FILE_WORDS)
      end
    end

    # This runs before the first prompt goes to the model. Only an opaque selection token comes back.
    def self.capture(front, spoken)
      return unless path(front[1], spoken)

      output, status = Open3.capture2(VncTool.binary, "this-mac", "--recovery-target")
      output.strip if status.success? && output.strip.match?(/\A[0-9a-f]{64}\z/)
    rescue SystemCallError
      nil
    end

    private

    def recovery_for(step, bundle)
      return unless @asks && @run&.recovery && !@run.replay? && !@run.menu && !@selected
      return unless step["action"] == "choose" && @run.said == @spoken
      return unless [step["menu"], step["says"]] == AgentRecovery.path(bundle, @spoken)

      @run.recovery
    end
  end
end
