# frozen_string_literal: true

require_relative "agent_session_replay_api"

module Wrangle
  # Replay in AgentSession: starts a replay request, carries its tool runs and questions, and takes over with pi.
  # Prepended to AgentSession.
  module AgentSessionReplay
    include AgentSessionReplayApi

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

      fresh_replay(front, name, ReplaySteps.granted(routine))
      @request = { id:, used: 0.0, held: 0.0 }
      @replay = AgentReplay.new(self, id:, name:, routine:, wait: @replay_wait, poll: @replay_poll)
      @replay.start
    end

    def fresh(front, text)
      @replay = nil
      @repaired = false
      super
    end

    def fresh_replay(front, name, granted)
      fresh(front, name)
      @run.granted = granted
      @run.replay!
    end

    def tool_done(id, run, stdout, stderr, report, code, tell = nil)
      if id.is_a?(AgentReplay::ToolToken)
        if @replay && @replay.tool_token.equal?(id)
          run.learn(report)
          forget_tool(tell)
          @replay.tool_finished(stdout, stderr, code)
        else
          forget_tool(tell)
        end
      else
        super
      end
    end

    def answered(id, yes)
      if @replay && @asked && @asked[:id] == id && @asked[:replay]
        @run.approved = yes ? @asked[:digest] : nil
        @asked = nil
        return if @correcting || @request&.dig(:halted) || @failure

        @replay.answered(yes)
      else
        super
      end
    end

    def correct(text)
      @correcting = !text.empty?
      super
    ensure
      @correcting = false
      @replay&.corrected unless text.empty?
    end

    def finish
      @replay = nil
      @asked = nil if @asked && @asked[:replay]
      super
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
      if @run.ran.any?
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
      front = replay_front
      app = front[0] if front[0] && !front[0].empty?
      bundle = front[1] if front[1] && !front[1].empty?
      { "app" => app, "bundle" => bundle, "site" => AgentSite.browser?(app, bundle) ? replay_site : "" }
    end
  end
end
