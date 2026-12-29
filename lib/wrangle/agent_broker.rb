# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"

module Wrangle
  # Runs the agent's Mac tool for pi, which asks for it over the line it already talks on (agent/extension.ts). So the
  # tool, which looks at the screen and clicks, is never pi's own child: under Wrangle Voice pi runs without the app's
  # permissions, and whatever pi asks for goes through AgentGuard. What the guard goes by (AgentRun) passes over pipes
  # between the two, so a changed pi cannot write a yes, or words the user never said. Part of AgentCommand.
  module AgentBroker
    include AgentPointer

    TOOL = "wrangle-tool"
    VERBS = %w[look act draw].freeze

    private

    def app_event(data)
      case data["type"]
      when "answer" then answered(data["id"], data["yes"] == true)
      when "hold" then hold(true)
      when "resume" then hold(false)
      when "say" then steer(data["text"].to_s.strip)
      when "stop" then stop("Stopped")
      end
    end

    # A device request is not a correction. Release only the speech hold; don't pin an app or steer pi.
    def steer(text)
      target = DeviceRequest.read(text)
      return correct(text) unless target

      emit("step", text: target.message)
      hold(false)
    end

    def tool_request(data)
      args = tool_args(data["placeholder"])
      return to_pi(type: "extension_ui_response", id: data["id"], cancelled: true) unless
        args && working? && !@replay && !group(0, tool_group)

      Sealed.unchanged!
      @acts = @acts.to_i + 1 if %w[act draw].include?(args.first)
      outputs = start_tool(args)
      Thread.new(data["id"], @run, @tool, @tell_tool) do |id, run, tool, tell|
        @queue << [:tool, [id, run, *finished(outputs, tool), tell]]
      end
    rescue DriverError => e
      tool_done(data["id"], @run, "", e.message, "", 1)
    end

    def start_tool(args)
      keep_pointer if %w[act replay-step].include?(args.first)
      report, its_end = IO.pipe
      env = @pi_env.merge(AgentRun::PIPES => "1", AgentPointer::KEPT => (@pointer ? "1" : nil))
      @tell_tool, *outputs, @tool = Open3.popen3(env, RbConfig.ruby, AgentCommand::EXE,
                                                 "agent-tool", *args, pgroup: true, AgentRun::REPORT => its_end)
      its_end.close
      tell_tool(@run.hand_over(held: @held))
      [*outputs, report]
    end

    # Its stdin stays open while it runs, for "hold"; the end of it counts as one (AgentRun#held?).
    def tell_tool(line)
      @tell_tool&.puts(line)
      @tell_tool&.flush
    rescue IOError, Errno::EPIPE
      nil
    end

    def finished(outputs, tool)
      texts = outputs.map { |io| Thread.new { io.read.force_encoding(Encoding::UTF_8).scrub } }.map(&:value)
      outputs.each(&:close)
      [*texts, tool.value.exitstatus]
    end

    # tell: the stdin of the tool that ended, if one was started.
    def tool_done(id, run, stdout, stderr, report, code, tell = nil)
      run.learn(report)
      forget_tool(tell)
      return to_pi(type: "extension_ui_response", id:, cancelled: true) unless working? && @run.equal?(run)

      # For pi to put the question and go on from there; the yes stays here.
      pending = run.pending&.slice("from", "question", "detail", "done")
      if pending && @withheld
        pending = pending.merge("question" => "Allow?", "detail" => "the proposed step", "done" => "")
      end
      done = final_clicks(run) if code&.zero? && @final_act && !@uncertain
      @completion = done
      to_pi(type: "extension_ui_response", id:,
            value: JSON.generate({ stdout:, stderr:, code:, pending:, done: }.compact))
    end

    # An observed effect proves a click, not what the page did with it. Require a literal click-only order,
    # in full: a description, a question, an extra clause or even one unobserved step goes back to the model.
    def final_clicks(run)
      return if @held || @asked || @acts != 1 || @corrections != 0 || run.pending || run.refused?
      return unless run.observed.positive? && run.observed == run.ran.size

      return unless run.ran.all? { (_1["step"].keys - %w[action says wait]).empty? }

      names = run.ran.map { _1.dig("step", "says").to_s }
      return unless names.all? { /\A[\p{L}\d -]{1,50}\z/.match?(_1) }
      return unless names.map { "click #{_1}" }.join(" then ").casecmp?(run.said.delete_suffix("."))

      "Clicked #{names.map { "“#{_1}”" }.join(", then ")}."
    end

    # Its process group may be another program's once it has gone, so a later stop must not signal it. pi may have asked
    # for the next tool already: that one is left alone.
    def forget_tool(tell)
      tell&.close
      @tell_tool = nil if @tell_tool.equal?(tell)
      @tool = nil unless group(0, tool_group)
    end

    def tool_args(text)
      args = JSON.parse(text.to_s)
      args if args.is_a?(Array) && args.all?(String) && VERBS.include?(args.first)
    rescue JSON::ParserError
      nil
    end

    def tool_group = @tool&.pid
  end
end
