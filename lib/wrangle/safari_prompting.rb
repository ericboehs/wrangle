# frozen_string_literal: true

require "digest"
require "json"

require_relative "safari_prompts"

module Wrangle
  # While Safari itself asks something, that is all a session shows and all it does: its text and its buttons take the
  # page's place until it is answered. A button that grants anything is pressed only with the user's yes to that prompt.
  module SafariPrompting
    # When a page does not answer for this many seconds, there may be a prompt by now. About as long in all as without.
    PATIENCE = [2, 4, 8, 16].freeze

    def prompt_note = @prompts&.note

    private

    def asked
      prompt = @prompts&.look(@window_id)
      # One that went away and comes back is another, whatever became of the press before.
      @unclear = nil unless prompt == @unclear
      prompt
    end

    # For whatever would read or change the page.
    def refuse_while_asked
      prompt = asked
      raise PromptUp, "#{prompt_text(prompt)} Nothing else works in this window until that is answered" if prompt
    end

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

    # Of one that asks for a password, or that could not be read whole, only the refusal.
    def offered(prompt)
      buttons = prompt["buttons"]
      # Two of the same name can't be told apart.
      buttons = buttons.select { |button| buttons.count(button) == 1 }
      return buttons unless prompt["secure"] || !prompt["complete"]

      buttons.select { |button| SafariPrompts.refusal?(prompt, button) }
    end

    def prompt_text(prompt)
      said = "“#{prompt["texts"].join(" ")}”"
      # Safari's own questions have a title or are sheets. An alert of the page's has neither.
      from_page = prompt["kind"] == "dialog" && prompt["title"].empty? && !prompt["secure"]
      text = from_page ? "The page shows a dialog, in its own words: #{said}." : "#{asker(prompt)}: #{said}."
      return "#{text} Only the user can fill that in." if prompt["secure"]

      prompt["complete"] ? text : "#{text} It could not be read whole, so only the user can agree to it."
    end

    # An alert is no window's: it may be about a page in another one.
    def asker(prompt)
      prompt["kind"] == "alert" ? "Safari asks, and all its windows wait for the answer" : "Safari asks"
    end

    # A look at the page, which never answers while Safari waits for its own alert. That one comes up a moment after the
    # click that caused it, so it may not have been there before the look.
    def look_at_page
      request = { "op" => "observe" }
      return page_request(request) unless @prompts

      PATIENCE.each_with_index do |seconds, index|
        return page_request(request, timeout: seconds)
      rescue BridgeTimeout
        prompt = asked
        return { "status" => "prompt", "prompt" => prompt } if prompt
        raise if index == PATIENCE.size - 1
      end
    end

    def answer_prompt(action, page, approve)
      prompt = page["prompt"]
      button = action["button"]
      raise Error, "That button was pressed once already. Ask the user to look" if @unclear == prompt
      raise StalePage, "What Safari asks changed or is gone. Observe again." unless asked == prompt

      approval(prompt, button, approve)
      press_prompt(prompt, button)
      @expect_navigation = true
      { "executed" => action["id"] }
    end

    # The yes is to this prompt and this button, asked for in this session, and good for one press.
    def approval(prompt, button, approve)
      return if SafariPrompts.refusal?(prompt, button)

      wanted = [prompt, button]
      given = approve == true && @wanted == wanted
      @wanted = given ? nil : wanted
      return if given

      raise ApprovalRequired, "#{prompt_text(prompt)} Pressing “#{button}” needs the user's yes; nothing was pressed"
    end

    def press_prompt(prompt, button)
      return if @prompts.press(@window_id, prompt, button) == :gone

      unclear(prompt, button)
    rescue DriverRefusal => e
      raise StalePage, "“#{button}” was not pressed: #{e.message.sub(/\A[a-z_]+: /, "")}. Observe again."
    rescue DriverError
      unclear(prompt, button)
    end

    def unclear(prompt, button)
      @unclear = prompt
      raise Error, "“#{button}” was pressed once, but the prompt did not visibly go away. " \
                   "Do not press it again; ask the user to look"
    end
  end
end
