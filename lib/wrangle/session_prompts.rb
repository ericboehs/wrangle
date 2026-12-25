# frozen_string_literal: true

module Wrangle
  # What Safari itself asks, in a session server's replies.
  module SessionPrompts
    private

    # A button of Safari's own prompt.
    def perform_answer(action, request, settle, expect)
      before = @page
      @session.act(action, @page, approve: request["approve"] == true)
      @acted += 1
      @page = settled(settle.to_f, before, expect)
      { "executed" => action["button"], "kind" => "prompt" }
    end

    # No model decides about it.
    def user_answers(page)
      raise PromptUp, "#{page["text"]} That is for the user to answer" if page["prompt"]
    end

    def approval_refusal(error)
      refusal("ApprovalRequired", error.message, terminal: false).merge(
        "hint" => "Ask the user about exactly this. Only after they say yes, act on the same ref again with --approve."
      )
    end
  end
end
