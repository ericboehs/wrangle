# frozen_string_literal: true

module Wrangle
  # A disposable first turn. No screen in this prompt; even the first UI input (including a look) waits here.
  # On cancellation the whole --no-session process goes away, so a draft cannot become conversation history.
  module AgentThinking
    private

    def session_event(data)
      if @draft
        return accept_draft(data) if data["type"] == "request"

        return @queue << [:quit]
      end
      return super unless data["type"] == "think"
      return if @request || @pi_started || @models.word_rules?

      text = data["text"].to_s.strip
      app = data["app"].to_s
      return if app.empty? || text.empty? || DeviceRequest.read(text)

      front = pinned_front(app)
      return unless front && ensure_pi

      route_origins(data, text)
      route_for(front, text)
      @draft = { text:, front:, events: [] }
      fresh(front, text)
      @request = { used: 0.0, held: 0.0 }
      note = "Use screen for anything that depends on what is visible. Never guess."
      to_pi(type: "prompt", message: "Spoken request without a picture: #{text}\n#{note}")
      @pi_turn = true
    end

    def accept_draft(data)
      front = pinned_front(data["app"].to_s)
      before = @restricted
      route_origins(data, @run.said)
      route_for(front, @run.said) if front
      unless front == @draft[:front] && data["text"] == @draft[:text] && Array(data["sounds"]).empty? &&
             !data["opened"] && @restricted == before
        @queue << [:quit]
        return
      end

      @request[:id] = data["id"]
      events = @draft[:events]
      @draft = nil
      announce_model if @show_model && !@switch
      emit("step", text: @draft_notice) if @draft_notice
      events.each { pi_event(_1) }
    end

    def emit(type, **fields)
      return super unless @draft

      @draft_notice = fields[:text] if type == "step"
    end

    def pi_event(data)
      return super unless @draft
      return super if @switch && data["type"] == "response" && data["id"] == @switch.first
      return if %w[message_update message_start tool_execution_update].include?(data["type"])

      @draft[:events] << data
      @queue << [:quit] if @draft[:events].size > 64
    end
  end
end
