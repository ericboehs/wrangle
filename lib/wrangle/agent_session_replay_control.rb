# frozen_string_literal: true

module Wrangle
  # Stop, tool end and correction for a replay: no pi until the replay has surely ended, and pi left alone on a stop.
  module AgentSessionReplayControl
    private

    def fresh(front, text)
      @replay = nil
      @replay_agent = nil
      @repaired = false
      @handover_token = @handover_prompt = nil
      @last_read = nil
      super
    end

    def fresh_replay(front, name, granted, agent_on: true)
      fresh(front, name)
      @replay_agent = agent_on
      @run.granted = granted
      @run.replay!
    end

    def handover_timeout(token)
      return unless @handover_prompt && @handover_token.equal?(token)

      @handover_token = nil
      if @pi_abort_pending
        @pi_abort_pending = false
        @stale_aborted_settles = @stale_aborted_settles.to_i + 1
      end
      send_handover_prompt
    end

    def send_handover_prompt
      prompt = @handover_prompt
      @handover_prompt = nil
      @handover_token = nil
      return unless prompt

      to_pi(type: "clear_queue")
      to_pi(type: "prompt", message: prompt)
      @pi_turn = true
    end

    def answered(id, yes)
      return handover_timeout(id) if @handover_token.equal?(id)

      if @replay && @asked && @asked[:id] == id && @asked[:replay]
        @run.no! unless yes
        @run.approved = yes ? @asked[:digest] : nil
        @asked = nil
        return if @correcting || @request&.dig(:halted) || @failure

        @replay.answered(yes)
      else
        super
      end
    end

    def finish
      @handover_token = @handover_prompt = nil
      @replay = nil
      @asked = nil if @asked && @asked[:replay]
      super
    end

    def tool_done(id, run, stdout, stderr, report, code, tell = nil)
      if id.is_a?(AgentReplay::ToolToken)
        run.learn(report)
        forget_tool(tell)
        if @request&.dig(:halted) && @replay
          finish
        elsif @replay && @replay.tool_token.equal?(id)
          @replay.tool_finished(stdout, stderr, code)
        end
      else
        super
      end
    end

    def halt(reason)
      return super unless @replay

      request = @request
      @failure ||= reason
      request[:halted] = true
      hold(true)
      id = tool_group
      group("TERM", id)
      answered(@asked[:id], false) if @asked
      if id
        Thread.new(id) do |tool|
          sleep AgentGroups::GRACE
          group("KILL", tool) if @tool&.pid == tool
        end
        Thread.new(request) do |waiting|
          sleep @settle
          @queue << [:wedged, waiting]
        end
      else
        finish
      end
    end

    def correct(text)
      @correcting = !text.empty?
      return super unless @replay && !text.empty?

      @run.approved = nil
      answered(@asked[:id], false) if @asked
      @run.correct(text)
      @corrections = @corrections.to_i + 1
      File.write(path("corrections"), @corrections.to_s)
      tell_tool("corrected")
      hold(false)
      @replay&.corrected(text)
    ensure
      @correcting = false
    end
  end
end
