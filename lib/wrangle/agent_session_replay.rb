# frozen_string_literal: true

require_relative "agent_session_replay_api"
require_relative "agent_session_replay_control"

module Wrangle
  # Replay in AgentSession: starts a replay request, carries its tool runs and questions, and takes over with pi.
  # Prepended to AgentSession.
  module AgentSessionReplay
    include AgentSessionReplayApi
    include AgentSessionReplayControl

    private

    def session_event(data)
      return replay_event(data) if data["type"] == "replay"

      super
    end

    def replay_event(data)
      id = data["id"]
      refused = ->(reason) { emit("failed", **{ request: id }.compact, text: reason) }
      return refused.call("The agent is still at work") if @request

      name = data["name"].to_s
      app = data["app"].to_s
      routine = data["routine"]
      begin
        ReplaySteps.validate(routine)
      rescue ReplaySteps::Invalid => e
        return refused.call(e.message)
      end
      return refused.call("Nothing was said") if name.empty? || app.empty?

      front = pinned_front(app)
      return refused.call("#{app} is no longer in front; nothing was sent") unless front

      agent_on = data.key?("agent") ? data["agent"] == true : true
      fresh_replay(front, name, ReplaySteps.granted(routine), agent_on:)
      @request = { id:, used: 0.0, held: 0.0 }
      to_pi(type: "clear_queue")
      abort_replay_turn
      @replay = AgentReplay.new(self, id:, name:, routine:, wait: @replay_wait, poll: @replay_poll)
      @replay.start
    end

    def abort_replay_turn
      return unless @pi_turn && !@pi_abort_pending

      to_pi(type: "abort")
      @pi_abort_pending = true
    end

    # While a replay owns the request, pi has no say: its UI requests are cancelled and its events ignored.
    # The settle of a turn aborted before the replay is consumed here, never handed to the replay or a handover.
    def pi_event(data)
      if @pi_abort_pending
        if data["type"] == "agent_settled"
          @pi_abort_pending = false
          @pi_turn = false
          send_handover_prompt if @handover_prompt
        elsif data["type"] == "extension_ui_request"
          to_pi(type: "extension_ui_response", id: data["id"], cancelled: true)
        end
        return
      end
      if @stale_aborted_settles.to_i.positive? && data["type"] == "agent_settled" && data["aborted"]
        @stale_aborted_settles -= 1
        return
      end
      return super unless @replay

      to_pi(type: "extension_ui_response", id: data["id"], cancelled: true) if data["type"] == "extension_ui_request"
    end

    def reply
      message = @message || {}
      text = Array(message["content"]).filter_map { |part| part["text"] if part["type"] == "text" }.join("\n").strip
      return failed(message["errorMessage"] || "pi did not finish with an answer") if
        %w[error aborted length toolUse].include?(message["stopReason"])
      return emit("done", **done_fields(""), silent: true) if text.empty? || text == AgentSession::SILENT

      emit("done", **done_fields(text))
    end

    def done_fields(text)
      fields = { text: }
      fields[:repaired] = true if @repaired
      if @run.ran.any? && !@run.refused?
        fields[:ran] = @run.ran
        fields[:end] = request_end(@run.ran)
      end
      fields
    end

    def request_end(ran)
      last = ran.last
      return nil unless last

      app = last["app"].to_s
      bundle = last["bundle"].to_s
      front, site = @last_read || begin
        read = replay_read_once(1)
        read ? [read[:front], read[:site]] : [[], ""]
      end
      app = front[0] if front[0] && !front[0].empty?
      bundle = front[1] if front[1] && !front[1].empty?
      site = "" unless AgentSite.browser?(app, bundle)
      { "app" => app, "bundle" => bundle, "site" => site.to_s }
    end
  end
end
