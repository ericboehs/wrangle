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

    # A yes to Safari's prompt says nothing about what has that number now.
    def refuse_approval(request)
      return unless request["approve"]

      raise ArgumentError, "--approve is only for a button of Safari's own prompt; observe again"
    end

    # No model decides about it.
    def user_answers(page)
      raise PromptUp, "#{page["text"]} That is for the user to answer" if page["prompt"]
    end

    def prompt_refusal(error)
      hint = if error.is_a?(ApprovalRequired)
               "Ask the user about exactly this. Only after they say yes, act on the same ref again with --approve."
             else
               "Do not press anything there again. Ask the user to look at Safari."
             end
      refusal(error.class.name.split("::").last, error.message, terminal: false).merge("hint" => hint)
    end
  end
end
