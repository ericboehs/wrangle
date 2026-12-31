# frozen_string_literal: true

module Wrangle
  # Records each step that surely succeeded on the run, for the app to remember it later. Prepended to AgentTool.
  module AgentRecord
    private

    def step(guard, checked, index, approved)
      @record_site = nil
      @observed = false
      result = super
      right_click = checked.step["action"] == "click" && checked.step["button"] == "right"
      @run.use_up_recovery unless result == AgentTool::ASK || right_click
      if result.zero?
        @run.terminal = checked.terminal&.after(checked.step)
        record_ran(guard, checked, record_site(checked))
      end
      result
    end

    # The tool prints the site first, before anything from the page; only that first line counts.
    def dispatch(checked, args)
      browser = tell_site?(checked)
      out, err, status = super(checked, browser ? args + ["--tell-site"] : args)
      observation(checked, out, err, status)
    end

    def observation(checked, out, err, status)
      browser = tell_site?(checked)
      action = checked.step["action"]
      @observed = err == (action == "click" ? "Observed click effect\n" : "Observed step: #{action}\n")
      return [out, err, status] unless browser

      if out.start_with?("site ")
        line, rest = out.split("\n", 2)
        @record_site = line.delete_prefix("site ").strip
        out = rest.to_s
      end
      [out, err, status]
    end

    def tell_site?(checked)
      checked.step["action"] != "open" && AgentSite.browser?(checked.app, checked.bundle)
    end

    def record_site(checked)
      return "" if checked.step["action"] == "open" || !AgentSite.browser?(checked.app, checked.bundle)

      @record_site.to_s
    end

    def record_ran(guard, checked, site)
      step = checked.step
      said = step["action"] == "type" ? guard.said?(step["text"].to_s) : true
      changed = !@out.to_s.include?(AgentTool::NOTHING_CHANGED)
      @run.observed_step if @observed && said && changed
      @run.record_ran("step" => step, "app" => checked.app.to_s, "bundle" => checked.bundle.to_s,
                      "site" => step["action"] == "open" ? "" : site, "said" => said, "changed" => changed)
    end
  end
end
