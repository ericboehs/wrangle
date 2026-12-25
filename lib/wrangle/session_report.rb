# frozen_string_literal: true

module Wrangle
  # How a session server describes a page to whoever decides next: what is there, what changed, and
  # what the page asked while it was held.
  module SessionReport
    private

    def describe(before, after)
      {
        "url" => after["url"], "title" => after["title"],
        "fingerprint" => after["fingerprint"][0, 12],
        "scroll" => after["scroll"], "text_chars" => after["text"].length,
        "actions" => after["actions"].each_with_index.map { |action, index| compact(action, index) },
        "changed" => change(before, after)
      }.merge(notes(before, after))
    end

    def notes(before, after)
      seen = before.is_a?(Hash) ? Array(before["dialogs"]) : []
      {
        # What the page asked while it was held, and what it was told. A confirm answered Cancel is
        # the reason a delete "did nothing", and the reader needs to know that to choose what is next.
        "dialogs" => presence_list(Array(after["dialogs"]) - seen),
        "frames_skipped" => (after["frames_skipped"] if after["frames_skipped"].to_i.positive?),
        "prompt" => after["prompt"] && after["text"],
        "prompt_note" => (@session.prompt_note if @session.respond_to?(:prompt_note)),
        "omitted_actions" => (after["omitted_actions"] if after["omitted_actions"].to_i.positive?)
      }.compact
    end

    def presence_list(list) = list.is_a?(Array) && !list.empty? ? list : nil

    def compact(action, index)
      {
        "ref" => index + 1, "kind" => action["kind"], "role" => action["role"],
        "label" => label(action), "value" => presence(action["value"])
      }.compact
    end

    # The whole point of the interactive mode: after an action, say what actually moved. An agent that
    # can see "nothing changed" can course-correct; one that only gets a page dump has to guess.
    def change(before, after)
      return nil unless before

      old = before["actions"].map { |action| label(action) }
      new = after["actions"].map { |action| label(action) }
      {
        "same_page" => before["fingerprint"] == after["fingerprint"],
        "url_changed" => before["url"] != after["url"],
        "title_changed" => before["title"] != after["title"],
        "text_delta" => after["text"].length - before["text"].length,
        "scroll_delta" => after["scroll"]["y"] - before["scroll"]["y"],
        "appeared" => (new - old).uniq.first(20),
        "disappeared" => (old - new).uniq.first(20)
      }
    end

    def label(action) = action["label"].to_s

    def presence(value) = value.nil? || value.to_s.empty? ? nil : value.to_s
  end
end
