# frozen_string_literal: true

module Wrangle
  # The Claude and ChatGPT apps. They can run code on this Mac and use connected accounts, so what goes into one is a
  # request to another agent: the voice agent may move around in them, and asks before anything that could send,
  # start or approve something. Part of AgentGuard.
  module AgentAiApps
    AI_APPS = %w[claude chatgpt com.anthropic.claudefordesktop com.openai.chat com.openai.codex].freeze
    AI_APPROVALS = /\b(?:approve|accept|allow|always|run|confirm|continue|connect|enable|yes|ok|retry|regenerate|
                        try\s+again)\b/ix

    private

    # A click on what the user did not name could be a ready-made prompt that sends itself, or an approval.
    def check_ai_click(step, app, bundle)
      return unless listed?(AI_APPS, app, bundle)

      label = step["says"].to_s
      return ask("this may approve or start something in #{app}") if label.match?(AI_APPROVALS)

      ask("you did not name this in #{app}") unless said?(label)
      ask("several places in #{app} say this, and the agent picked one") if step["number"]
    end

    # Space presses whatever button has the keyboard.
    def check_ai_key(key, app, bundle)
      ask("space may press a button in #{app}") if key == "space" && listed?(AI_APPS, app, bundle)
    end
  end
end
