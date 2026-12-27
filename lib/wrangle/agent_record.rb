# frozen_string_literal: true

module Wrangle
  # Records each step that surely succeeded on the run, for the app to remember it later. Prepended to AgentTool.
  module AgentRecord
    private

    def step(guard, checked, index, approved)
      site = record_site(checked)
      result = super
      record_ran(guard, checked, site) if result.zero?
      result
    end

    def record_site(checked)
      return "" if checked.step["action"] == "open" || !AgentSite.browser?(checked.app, checked.bundle)

      AgentSite.front_site(mac: @mac)
    end

    def record_ran(guard, checked, site)
      step = checked.step
      said = step["action"] == "type" ? guard.said?(step["text"].to_s) : true
      changed = !@out.to_s.include?(AgentTool::NOTHING_CHANGED)
      @run.record_ran("step" => step, "app" => checked.app.to_s, "bundle" => checked.bundle.to_s,
                      "site" => step["action"] == "open" ? "" : site, "said" => said, "changed" => changed)
    end
  end
end
