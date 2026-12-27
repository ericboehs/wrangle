# frozen_string_literal: true

module Wrangle
  # `agent-tool replay-step STEP`: one saved step, through the same checks as an act step. Prepended to AgentTool.
  module AgentToolReplay
    def run_step(step, site: "")
      @require_site = site.to_s.empty? ? nil : site.to_s
      Pointer.show_here
      @shot = nil
      refuse("the last press was not confirmed; report it and stop") if @run.playback_pending
      pending = @run.take_pending
      guard = @guard.call
      checked = guard.checked_steps([step]).first
      approved = still_approved(guard, checked, 0, pending)
      step(guard, checked, 0, approved)
    end
  end
end
