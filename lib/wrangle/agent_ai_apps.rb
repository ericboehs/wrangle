# frozen_string_literal: true

module Wrangle
  # The Claude and ChatGPT apps, and others that run coding agents. They can run code on this Mac and use connected
  # accounts, so what goes into one is a request to another agent: the voice agent may move around in them, and asks
  # before anything that could send, start or approve something. Part of AgentGuard.
  module AgentAiApps
    AI_APPS = %w[claude chatgpt codex com.anthropic.claudefordesktop com.openai.chat com.openai.codex
                 com.t3tools.t3code sh.paseo.desktop].freeze
    AI_APPROVAL_WORDS = ["approve", "accept", "agree", "allow", "always", "run", "execute", "proceed", "confirm",
                         "continue", "connect", "enable", "yes", "ok", "okay", "retry", "regenerate",
                         'try\\s+again'].freeze
    AI_APPROVALS = /\b(?:#{AI_APPROVAL_WORDS.join("|")})\b/i

    # What the Mac tool looks for in the button a click really lands on: the label "tests" is found in "Run tests" too.
    # Only a click or a key that presses a button gets the wider list there, so moving around and typing do not ask.
    # rubocop:disable Metrics/AbcSize
    def strict(*checked)
      extra = checked.any?(&:clear_text) ? ["--clear-text"] : []
      if checked.one? && (recovery = checked.first.recovery)
        token, words = recovery.split("\t", 2)
        extra += ["--recoverable", token]
        extra += ["--recovery-words", words] if words && !words.empty?
      end
      patterns = [self.class::RISK]
      if checked.any? { %w[com.apple.notes com.apple.finder].include?(normalize(_1.bundle)) }
        patterns << "\\bpermanent(?:ly)?\\b"
      end
      patterns << "\\b(?:#{AI_APPROVAL_WORDS.join("|")})\\b" if checked.any? { ai_press?(_1) }
      if checked.any? { _1.step["action"] == "choose" }
        patterns << self.class::LABELS.source << "(?x:#{AgentMenus::ALWAYS.source})"
      end
      return self.class::STRICT + extra if patterns.one?

      ["--refuse-text", "(?i)(?:#{patterns.join("|")})", *extra]
    end

    # rubocop:enable Metrics/AbcSize

    private

    def ai_press?(checked)
      return false unless listed?(AI_APPS, checked.app, checked.bundle)

      step = checked.step
      %w[click choose].include?(step["action"]) ||
        (step["action"] == "key" && step["key"].match?(/(?:\A|\+)(?:Return|space)\z/)) ||
        (step["action"] == "type" && newline?(step["text"]))
    end

    # A click on what the user did not name could be a ready-made prompt that sends itself, or an approval.
    def check_ai_click(step, app, bundle)
      return unless listed?(AI_APPS, app, bundle)

      label = step["says"].to_s
      return ask("this may approve or start something in #{app}") if label.match?(AI_APPROVALS)

      ask("you did not name this in #{app}") unless said?(label)
      ask("several places in #{app} say this, and the agent picked one") if step["number"] || step["near"]
    end

    # Space presses whatever button has the keyboard.
    def check_ai_key(key, app, bundle)
      ask("space may press a button in #{app}") if key == "space" && listed?(AI_APPS, app, bundle)
    end
  end
end
