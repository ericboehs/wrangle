# frozen_string_literal: true

require "uri"

module Wrangle
  # The card lines for a saved routine: every line visible, where it acts when that changes, and where it ends.
  module ReplayStepsCard
    module_function

    def lines(kept, ending)
      previous = nil
      card = kept.map do |entry|
        where = location(entry)
        key = where && where[0, 2]
        text = AgentGuard.words(entry["step"])
        text += " #{where[0]} #{where[2]}" if entry["step"]["action"] != "open" && where && key != previous
        previous = key
        AgentGuard.visible(text)
      end
      last = kept.last
      card << AgentGuard.visible(end_line(last, ending)) if last && end_line(last, ending)
      card
    end

    def location(entry)
      step = entry["step"]
      return open_location(entry, step) if step["action"] == "open"

      site = entry["site"].to_s.strip
      return ["on", AgentSite.normalize(site), site] unless site.empty?

      app = entry["app"].to_s
      app.empty? ? nil : ["in", AgentSite.normalize_app(app), app]
    end

    def open_location(entry, step)
      if step["url"]
        host = URI.parse(step["url"]).host&.downcase
        return ["on", AgentSite.normalize(host), host] if host && !host.empty?
      end
      app = entry["app"].to_s
      return nil if app.empty? || app == "browser"

      ["in", AgentSite.normalize_app(app), app]
    end

    def end_line(last, ending)
      app_diff = end_app_diff?(last, ending)
      site_diff = !AgentSite.same_site?(end_site(last), ending["site"].to_s)
      return nil unless app_diff || site_diff

      parts = []
      parts << "in #{ending["app"]}" if app_diff && !ending["app"].to_s.empty?
      parts << "on #{ending["site"]}" if site_diff && !ending["site"].to_s.strip.empty?
      parts << "in #{ending["app"]}" if parts.empty? && !ending["app"].to_s.empty?
      parts.empty? ? nil : "Ends #{parts.join(" ")}"
    end

    def end_app_diff?(last, ending)
      if last["step"]["action"] == "open" && last["app"].to_s == "browser"
        !AgentSite.browser?(ending["app"], ending["bundle"])
      else
        !AgentSite.same_app?(last["app"], last["bundle"], ending["app"], ending["bundle"])
      end
    end

    def end_site(last)
      step = last["step"]
      if step["action"] == "open" && step["url"]
        host = URI.parse(step["url"]).host&.downcase
        return host if host && !host.empty?
      end
      last["site"].to_s
    end
  end
end
