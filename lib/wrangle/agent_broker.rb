# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"

module Wrangle
  # Runs the agent's Mac tool for pi, which asks for it over the line it already talks on (agent/extension.ts). So the
  # tool, which looks at the screen and clicks, is never pi's own child: under Wrangle Voice pi runs without the app's
  # permissions, and whatever pi asks for goes through AgentGuard. Part of AgentCommand.
  module AgentBroker
    TOOL = "wrangle-tool"
    VERBS = %w[look act draw].freeze

    private

    def tool_request(data)
      args = tool_args(data["placeholder"])
      return to_pi(type: "extension_ui_response", id: data["id"], cancelled: true) unless
        args && working? && !group(0, tool_group)

      Sealed.unchanged!
      input, *outputs, @tool = Open3.popen3(@tool_env, RbConfig.ruby, AgentCommand::EXE, "agent-tool", *args,
                                            pgroup: true)
      input.close
      Thread.new(data["id"], @tool) { |id, tool| @queue << [:tool, [id, *finished(outputs, tool)]] }
    rescue DriverError => e
      tool_done(data["id"], "", e.message, 1)
    end

    def finished(outputs, tool)
      texts = outputs.map { |io| Thread.new { io.read.force_encoding(Encoding::UTF_8).scrub } }.map(&:value)
      outputs.each(&:close)
      [*texts, tool.value.exitstatus]
    end

    def tool_done(id, stdout, stderr, code)
      to_pi(type: "extension_ui_response", id:, value: JSON.generate(stdout:, stderr:, code:))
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
