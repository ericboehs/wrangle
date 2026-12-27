# frozen_string_literal: true

module Wrangle
  # Replay additions to AgentGuard: raw steps without parsing, public said?, and approved addresses.
  module AgentGuardReplay
    # As checked, without parsing: every refusal and question stays.
    def checked_steps(steps, selected: nil)
      look
      steps = Array(steps)
      refuse("no step 1") if steps.empty?
      result = check_all(steps, selected)
      pin(steps)
      remember_selection
      result
    end

    private

    def check_site(url)
      return if @run&.granted&.include?(url)

      super
    end
  end

  # The front page's host for replay checks.
  module AgentGuardReplayClass
    def site = AgentSite.front_site
  end
end
