# frozen_string_literal: true

require_relative "agent_session_replay_reads"

module Wrangle
  # What AgentReplay asks of the session: its front, its tool runs, questions, and how the request ends.
  module AgentSessionReplayApi
    include AgentSessionReplayReads

    def initialize(settle: AgentSession::SETTLE, replay_wait: AgentReplay::WAIT, replay_poll: AgentReplay::POLL, **rest)
      @replay_wait = replay_wait
      @replay_poll = replay_poll
      super(settle: settle, **rest)
    end

    def replay_run = @run
    def replay_pending = @run.pending
    def replay_held? = @held
    def replay_stopping? = @request.nil? || @request[:halted] || !@failure.nil?
    def replay_site = AgentGuard.site

    def replay_front
      Array(@front.call).map(&:to_s)
    end

    def replay_emit_step(text) = emit("step", text:)

    def replay_schedule(token, delay)
      Thread.new do
        sleep delay
        @queue << [:replay, token]
      end
    end

    def replay_start_tool(token, args)
      outputs = start_tool(args)
      Thread.new(token, @run, @tool, @tell_tool) do |id, run, tool, tell|
        @queue << [:tool, [id, run, *finished(outputs, tool), tell]]
      end
    end

    def replay_ask(pending, _replay)
      id = (@asks_made = @asks_made.to_i + 1)
      @asked = { id:, digest: pending["digest"], replay: true, detail: pending["detail"] }
      emit("ask", id:, question: pending["question"], detail: pending["detail"])
      Thread.new(id) { sleep @wait and @queue << [:timeout, id] }
    end

    def replay_pin_front
      name, bundle = @front.call
      here = [name.to_s, bundle.to_s]
      @run.pin(*here) if !here.first.empty? && !@run.pins.include?(here) && allowed?(here)
    end

    def replay_done(text:, confirmed: true)
      @replay = nil
      @asked = nil
      end_tool
      release_pointer
      hold(false)
      ran = @run.ran
      fields = { text:, replayed: true }
      if confirmed && !@run.refused? && ran.any?
        fields[:ran] = ran
        fields[:end] = request_end(ran)
      end
      emit("done", **fields)
      @request = nil
    end

    def replay_failed(reason)
      @replay = nil
      @asked = nil
      @failure = reason
      finish
    end

    # A handover contains even steps that failed or were never attempted. Route the saved data, not
    # just what the user named this time. Never add these words to the guard's record of spoken text.
    def replay_route?(routine)
      return false unless @models&.restricted?

      words = [@run.said, routine["request"], *routine["steps"].flat_map { _1["step"].values }].join("\n")
      route_for(@front.call, words)
      routine["steps"].each { route_saved_step(_1, words) }
      true
    end

    def route_saved_step(entry, words)
      step = entry["step"]
      app = entry["app"].to_s
      site = entry["site"].to_s
      site = :opening if site.empty? && step["action"] == "open"
      route_for([app, entry["bundle"]], words, site:) unless app.empty?
      route_for([step["app"], ""], words, site: :opening) if step["app"]
      route_for(["browser", ""], words, site:) if site != :opening && !site.empty?
      route_for(["browser", ""], words, site: URI.parse(step["url"]).host.to_s) if step["url"]
    end

    def replay_handover(prompt)
      unless ensure_pi
        replay_failed(@pi_problem)
        return
      end
      @replay = nil
      @asked = nil
      @repaired = true
      @last_read = nil # The agent goes on elsewhere.
      @message = nil
      @failure = nil
      hold(false)
      emit("step", text: "The way has changed, so the agent goes on")
      @handover_prompt = prompt
      if @pi_abort_pending
        @handover_token = Object.new
        Thread.new(@handover_token) do |token|
          sleep 2
          @queue << [:timeout, token]
        end
      else
        send_handover_prompt
      end
    end
  end
end
