# frozen_string_literal: true

require "digest"
require "json"

require_relative "observation"
require_relative "safari_prompts"

module Wrangle
  # How a question of Safari's own is shown: as an observation, with its words quoted and its buttons as actions.
  module SafariPromptPage
    private

    # An observation like a page's, so that everything that reads one works. The page itself is not read: one that waits
    # for its own alert would not answer.
    def prompt_page(prompt)
      print = Digest::SHA256.hexdigest(JSON.generate(prompt))[0, 16]
      actions = offered(prompt).each_with_index.map do |button, index|
        free = SafariPrompts.refusal?(prompt, button)
        { "id" => "prompt-#{print}-#{index}", "kind" => "prompt", "role" => "button", "button" => button,
          "label" => free ? button : "#{button} (asks the user first)" }
      end
      state = { "url" => @expected_url.to_s, "title" => "", "text" => prompt_text(prompt), "actions" => actions,
                "scroll" => { "y" => 0, "height" => 0 }, "marker" => "prompt-#{print}", "page_key" => {},
                "guards" => {}, "prompt" => prompt }
      state.merge("fingerprint" => Observation.fingerprint(state))
    end

    # A page answers for itself, and may lie: nothing it says is ever taken for Safari's own prompt.
    def only_the_page(state)
      state.delete("prompt")
      actions = state["actions"]
      actions.reject! { |action| action.is_a?(Hash) && action["kind"] == "prompt" } if actions.is_a?(Array)
    end

    # Of one that asks for a password, or that could not be read whole, only the refusal.
    def offered(prompt)
      buttons = prompt["buttons"]
      # Two of the same name can't be told apart.
      buttons = buttons.select { |button| buttons.count(button) == 1 }
      return buttons unless prompt["secure"] || !prompt["complete"]

      buttons.select { |button| SafariPrompts.refusal?(prompt, button) }
    end

    # Each text as a JSON string, so that none can end its own quotation and go on as if Wrangle said it.
    def prompt_text(prompt)
      text = "#{asker(prompt)}: #{prompt["texts"].map { JSON.generate(_1) }.join(" ")}. " \
             "Names and addresses in it come from the site."
      text += " It was last seen a moment ago and can't be checked now; bring the window into view." if @unsure
      return "#{text} Only the user can fill that in." if prompt["secure"]

      prompt["complete"] ? text : "#{text} It could not be read whole, so only the user can agree to it."
    end

    # Safari's own questions have a title or are sheets. An alert of the page's has neither. One that all of Safari
    # waits for is no window's.
    def asker(prompt)
      case prompt["kind"]
      when "alert" then "Safari asks, perhaps about another window, and all its windows wait for the answer"
      when "sheet" then "Safari asks"
      else prompt["title"].empty? && !prompt["secure"] ? "The page shows a dialog, in its own words" : "Safari asks"
      end
    end
  end
end
