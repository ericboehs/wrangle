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
    TOOL = "wrangle-tool"
    VERBS = %w[look act draw].freeze

    private

    def tool_request(data)
      args = tool_args(data["placeholder"])
      return to_pi(type: "extension_ui_response", id: data["id"], cancelled: true) unless
        args && working? && !group(0, tool_group)

      Sealed.unchanged!
      outputs = start_tool(args)
      Thread.new(data["id"], @run, @tool) { |id, run, tool| @queue << [:tool, [id, run, *finished(outputs, tool)]] }
    rescue DriverError => e
      tool_done(data["id"], @run, "", e.message, "", 1)
    end

    def start_tool(args)
      report, its_end = IO.pipe
      @tell_tool, *outputs, @tool = Open3.popen3(@pi_env.merge(AgentRun::PIPES => "1"), RbConfig.ruby, AgentCommand::EXE,
                                                 "agent-tool", *args, pgroup: true, AgentRun::REPORT => its_end)
      its_end.close
      tell_tool(@run.hand_over(held: @held))
      [*outputs, report]
    end

    # Its stdin stays open while it runs, for "hold" and "resume".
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

    def tool_done(id, run, stdout, stderr, report, code)
      run.learn(report)
      forget_tool
      # For pi to put the question and go on from there; the yes stays here.
      pending = run.pending&.slice("from", "question", "detail", "done")
      to_pi(type: "extension_ui_response", id:, value: JSON.generate({ stdout:, stderr:, code:, pending: }.compact))
    end

    # Its process group may be another program's once it has gone, so a later stop must not signal it.
    def forget_tool
      @tell_tool&.close
      @tell_tool = nil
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
