# frozen_string_literal: true

module Wrangle
  # `agent-tool replay-step` is started by AgentSession alone, never by pi's list of verbs.
  module AgentCommandReplay
    def tool(argv)
      return AgentReplay.tool(argv) if argv.first == "replay-step"

      super
    end
  end
end
