# frozen_string_literal: true

module Wrangle
  # A checked step in plain words, for the question the user is asked. Part of AgentGuard, on the class itself.
  module AgentWords
    def words(step)
      case step["action"]
      when "click" then click_words(step)
      when "choose" then "Choose “#{step["menu"]}” > “#{step["says"]}”"
      when "key" then key_words(step["key"])
      when "type" then "Type exactly “#{step["text"].to_s.gsub(/\r\n|[\r\n]/, "⏎").gsub("\\n", "⏎")}”"
      when "open" then "Open #{[step["url"], step["app"]].compact.join(" in ")}"
      when "wheel" then ScrollPhrase.words(step)
      when "seek"
        return "Seek to #{step["at"]} seconds on YouTube" if step["at"]

        "Skip #{step["seconds"].negative? ? "back" : "forward"} #{step["seconds"].abs} seconds"
      when "place" then WindowWords.describe(step["to"])
      when "select" then "Select #{selection(step)}"
      else step["action"].to_s
      end
    end

    def click_words(step)
      verb = { "right" => "Right-click" }.fetch(step["button"]) { step["count"].to_i > 1 ? "Double-click" : "Click" }
      card = " for “#{step["near"]}”" if step["near"]
      "#{verb} “#{step["says"]}”#{card}#{SelectPhrase.which(step["number"])}"
    end

    def key_words(combo)
      keys = combo.split("+").map { |key| KEY_NAMES.fetch(key) { key.size == 1 ? key.upcase : key } }
      "Press #{keys.join("-")}"
    end

    def selection(step)
      return "#{step["unit"]} #{step["number"]}" if step["unit"] && !step["says"] && step["number"] != -1

      which = { nil => "", -1 => "last " }.fetch(step["number"]) { "##{step["number"]} " }
      return "#{which}from “#{step["says"]}” to “#{step["to"]}”" if step["to"]

      [which + step["unit"].to_s, ("“#{step["says"]}”" if step["says"])].reject { _1.to_s.empty? }.join(" ")
    end

    KEY_NAMES = { "super" => "Command", "ctrl" => "Control", "alt" => "Option", "shift" => "Shift", "space" => "Space",
                  "BackSpace" => "Delete", "Delete" => "Forward Delete" }.freeze
  end
end
