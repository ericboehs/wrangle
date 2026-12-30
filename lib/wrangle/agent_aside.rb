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
      return if @request[:aside] && !%w[stop changed withdraw].include?(data["type"])

      case data["type"]
      when "aside" then reserve(data["id"])
      when "withdraw" then withdraw(data["id"])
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

    # The app never started a step. A ready sent just before withdrawal is stale too.
    def withdraw(id)
      return unless id && id == @request[:aside]

      @request.delete(:aside)
      @request.delete(:granted)
      settle(@request.delete(:settled)) if @request[:settled]
    end

    def tool_request(data)
      if @request&.dig(:aside)
        if tool_args(data["placeholder"]) == ["look"]
          value = JSON.generate(stdout: "The user did something meanwhile. Look again.", stderr: "", code: 2)
          return raw_send(type: "extension_ui_response", id: data["id"], value:)
        end
        return raw_send(type: "extension_ui_response", id: data["id"], cancelled: true)
      end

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
      action = "unknown" if action == "unverified-close" && @models&.restricted?
      detail = " (#{action})" if ACTIONS.include?(action) && !@models&.restricted?
      note = case action
             when "unknown" then "a local step may or may not have run"
             when "unverified-close" then "Couldn't check whether it closed"
             else "the user did something else#{detail}"
             end
      to_pi(type: "steer", message: "Observation only: #{note}. " \
                                    "Do not repeat it. Look again before continuing.")
    end

    def remark(data)
      return if @asked || @replay

      text = data["text"].to_s.strip
      @run.approved = nil
      route_origins(data, text)
      route_live(text)
      if data["directed"] == true
        pin_spoken_app(data["app"]) unless data["fallback"] || text.empty?
        @run.correct(text)
        to_pi(type: "steer", message: "The user adds (spoken, may be misheard): #{JSON.generate(text)}")
        emit("received")
      else
        to_pi(type: "steer", message: "The user said, perhaps not to you (not authorization): #{JSON.generate(text)}")
      end
    end
  end
end
