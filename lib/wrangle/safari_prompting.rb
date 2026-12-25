# frozen_string_literal: true

require_relative "safari_prompt_page"
require_relative "safari_prompts"

module Wrangle
  # While Safari itself asks something, that is all a session shows and all it does: its text and its buttons take the
  # page's place until it is answered. A button that grants anything is pressed only with the user's yes to that prompt.
  module SafariPrompting
    include SafariPromptPage

    def prompt_note = @prompts&.note

    private

    # What Safari asks now, or nil. Not known is not "nothing": what was last seen still holds then.
    # `tab`: whether to make sure first that it is about this session's tab. An alert is about all of Safari.
    def asked(tab: true)
      return unless @prompts

      seen = @prompts.look(@window_id, keen: !@up.nil?)
      if tab && seen.is_a?(Hash) && seen["kind"] != "alert"
        in_own_tab
        seen = @prompts.look(@window_id, keen: true)
      end
      remember(seen) unless seen == :unknown
      @up
    end

    # A yes and a press were for one prompt. Once another or none is seen, they are over. One that is only partly read
    # may still be the same.
    def remember(seen)
      @up = seen
      @wanted = nil unless @wanted && seen && @wanted.first == seen
      @unclear = nil if @unclear && (seen.nil? || (seen["complete"] && seen != @unclear))
    end

    # Raises when the user moved on to another tab, and brings back this session's own.
    def in_own_tab
      @bridge.request("check", scope: scope)
    rescue BridgeCallError => e
      poison(ScopeLost.new(e.message)) if e.scope?
      raise
    end

    # For whatever would read or change the page.
    def refuse_while_asked
      prompt = asked
      raise PromptUp, "#{prompt_text(prompt)} Nothing else works in this window until that is answered" if prompt
    end

    # A look at the page, which never answers while Safari waits for its own alert. That one comes up a moment after the
    # click that caused it, so it may not have been there before the look. Throws the prompt, so that nothing in the
    # page's own answer can stand for one.
    def look_at_page
      request = { "op" => "observe" }
      return page_request(request) unless @prompts

      page_request(request, waiting: lambda {
        prompt = asked(tab: false)
        throw :prompt, prompt if prompt
      })
    end

    def answer_prompt(action, page, approve)
      prompt = page["prompt"]
      button = action["button"]
      now = asked
      raise PromptUnclear, "A button of that prompt was pressed once already" if @unclear && @unclear == prompt
      raise StalePage, "What Safari asks changed or is gone. Observe again." unless now == prompt

      approval(prompt, button, approve)
      press_prompt(prompt, button)
      @expect_navigation = true
      { "executed" => action["id"] }
    end

    # The yes is to this prompt and this button, asked for in this session, and good for one press.
    def approval(prompt, button, approve)
      wanted = [prompt, button]
      given = approve == true && @wanted == wanted
      @wanted = nil
      return if given || SafariPrompts.refusal?(prompt, button)

      @wanted = wanted
      raise ApprovalRequired, "#{prompt_text(prompt)} Pressing “#{button}” needs the user's yes; nothing was pressed"
    end

    def press_prompt(prompt, button)
      return @up = nil if @prompts.press(@window_id, prompt, button) == :gone

      unclear(prompt, button)
    rescue DriverRefusal => e
      raise StalePage, "“#{button}” was not pressed: #{e.message.sub(/\A[a-z_]+: /, "")}. Observe again."
    rescue DriverError
      unclear(prompt, button)
    end

    def unclear(prompt, button)
      @unclear = prompt
      raise PromptUnclear, "“#{button}” was pressed once, but the prompt did not visibly go away"
    end
  end
end
