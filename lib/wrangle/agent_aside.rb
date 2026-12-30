# frozen_string_literal: true

module Wrangle
  # The voice app owns input from `ready` to `changed`. A hold alone isn't a barrier:
  # a tool may still be pressing a key, or waiting for the answer to a prepared click.
  module AgentAside
    ACTIONS = %w[wheel play pause seek mute unmute volume key open settings hide place click].freeze

    private

    def app_event(data)
      return super unless working?
      return if data.key?("request") && data["request"] != @request[:id]
      return if @request[:aside] && !%w[stop changed].include?(data["type"])

      case data["type"]
      when "aside" then reserve(data["id"])
      when "changed" then changed(data)
      when "remark" then remark(data)
      else super
      end
    end

    def reserve(id)
      return unless id.is_a?(Integer) && @held && !@asked && !@replay

      @request[:aside] = id
      @run.take_pending
      @completion = nil
      @uncertain = true
      tell_tool("corrected")
      grant unless @tell_tool
    end

    def grant
      return unless working? && @request[:aside] && !@request[:granted] && !tool_group

      @run.take_pending
      release_pointer
      @request[:granted] = true
      emit("ready", id: @request[:aside])
    end

    def tool_request(data)
      return raw_send(type: "extension_ui_response", id: data["id"], cancelled: true) if @request&.dig(:aside)

      if @request&.dig(:refresh)
        unless tool_args(data["placeholder"]) == ["look"]
          value = JSON.generate(stdout: "Screen changed. Look again before acting.", stderr: "", code: 2)
          return to_pi(type: "extension_ui_response", id: data["id"], value:)
        end
        @request[:looking] = data["id"]
      end
      super
    end

    def tool_done(id, run, stdout, stderr, report, code, tell = nil)
      super
      return unless working? && @run.equal?(run)

      @request.delete(:refresh) if @request.delete(:looking) == id && code&.zero?
      grant if @request[:aside]
    end

    def settle(data)
      return super unless working? && @request[:aside]

      @request[:settled] = data
    end

    def changed(data)
      return unless @request[:granted] && data["id"] == @request[:aside]

      @request.delete(:aside)
      @request.delete(:granted)
      @request[:refresh] = true
      return settle(@request.delete(:settled)) if @request[:settled]
      return unless data["action"]

      # Even in the same app, a tab change can replace the selection. Never spend
      # an earlier select-all/delete exception on the new document.
      @run.last_all = nil
      @run.use_up_clear
      action = data["action"]
      detail = " (#{action})" if ACTIONS.include?(action) && !@models&.restricted?
      to_pi(type: "steer", message: "Observation only: the user did something else#{detail}. " \
                                    "Do not repeat it. Look again before continuing.")
    end

    def remark(data)
      return if @asked || @replay

      text = data["text"].to_s.strip
      @run.approved = nil
      route_origins(data, text)
      route_live(text)
      if data["directed"] == true
        @run.correct(text)
        to_pi(type: "steer", message: "The user adds (spoken, may be misheard): #{JSON.generate(text)}")
      else
        to_pi(type: "steer", message: "The user said, perhaps not to you (not authorization): #{JSON.generate(text)}")
      end
    end
  end
end
