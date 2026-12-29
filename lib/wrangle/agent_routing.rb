# frozen_string_literal: true

module Wrangle
  # Only the broker may release a prompt, correction or tool reply. Changing models is an acknowledgement
  # barrier, not a fire-and-forget command: the previous provider must never see a restricted result.
  module AgentRouting
    private

    def route_for(front, words, site: nil)
      return unless @models&.restricted?
      raise DriverError, "Cannot choose the agent model: the front app is unknown." if Array(front).first.to_s.empty?

      unknown = false
      model = @models.match(front, words, site:) { unknown = true }
      return if !model || (unknown && @named_rule)
      raise DriverError, "Two model rules conflict. Start a new conversation." if @named_rule && @restricted != model

      @named_rule = true unless unknown
      @restricted = model
    end

    def tool_request(data)
      route_for(@front.call, @run.said) if @models&.restricted?
      super
    end

    def to_pi(message)
      return super unless @models && outbound?(message)
      return unless working?

      if @models.restricted?
        @run.ran.each do |entry|
          site = entry.dig("step", "action") == "open" ? :opening : entry["site"]
          route_for([entry["app"], entry["bundle"]], @run.said, site:)
        end
        route_for(@front.call, @run.said)
      end
      @original_prompt = message if message[:type] == "prompt"
      (@outbox ||= []) << message
      release_messages
    end

    def outbound?(message)
      %w[prompt steer].include?(message[:type]) || (message[:type] == "extension_ui_response" && message[:value])
    end

    def release_messages
      return if @switch || !working?

      # The front page may have changed while pi was looking up a provider or checking its credentials.
      route_for(@front.call, @run.said) if @models.restricted?
      wanted = @restricted || @usual
      return switch_command("get_state") if @usual && !@default && !@restricted
      return switch_command("set_model", wanted) if wanted && wanted != @selected

      @outbox.shift(@outbox.length).each { raw_send(_1) }
    end

    def switch_command(type, target = nil)
      id = "route-#{@sequence = @sequence.to_i + 1}"
      @switch = [id, target]
      provider, model = target&.split("/", 2)
      raw_send({ type:, id:, provider:, modelId: model }.compact)
    end

    def model_response(data)
      _, target = @switch
      @switch = nil
      return unless working?

      model = target ? data["data"] : data.dig("data", "model")
      actual = "#{model["provider"]}/#{model["id"]}" if data["success"] && model.is_a?(Hash)
      if target.nil? && actual
        @default = @selected = actual
      elsif target && actual == target
        @selected = target
      elsif target && fallback?
        fallback
      else
        raise DriverError, "The required agent model is unavailable. Nothing else was sent."
      end
      release_messages
    end

    def fallback?
      !@restricted && @usual && @default && @usual != @default && @acts.zero? && @run.ran.empty? &&
        @corrections.zero? && !@repaired && !@held && !@asked && working?
    end

    def fallback
      @usual = @default
      emit("step", text: "The chosen model is unavailable. Using pi’s default.")
    end

    def settle(data)
      if @message&.dig("stopReason") == "error" && fallback? && !data["aborted"]
        fallback
        @message = nil
        return to_pi(@original_prompt)
      end
      super
    end

    def finish
      @switch = nil
      @outbox&.clear
      @original_prompt = nil
      super
    end

    def pi_event(data)
      return model_response(data) if @switch && data["type"] == "response" && data["id"] == @switch.first

      if data["type"] == "response" && data["command"] == "prompt" && !data["success"] && fallback?
        fallback
        return to_pi(@original_prompt)
      end

      super
    end
  end
end
