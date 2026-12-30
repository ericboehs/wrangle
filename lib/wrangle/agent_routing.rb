# frozen_string_literal: true

module Wrangle
  # Match the actual sources of a tool's pictures before handing over its result.
  module AgentSources
    class UnknownFront < DriverError; end

    private

    def route_live(words = @run.said)
      return unless @models&.restricted?

      front = routing_front
      raise UnknownFront, "Cannot choose the agent model: the front app is unknown." if Array(front).first.to_s.empty?

      route_for(front, words)
    end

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
      route_live if working?
      super
    rescue UnknownFront
      raw_send(type: "extension_ui_response", id: data["id"], cancelled: true)
      raise
    end

    # Each step replaces the JPEG, but its text remains in the batch. Check every capture, including the
    # end of the icon search. One uncertain source invalidates the entire result, not just the pixels.
    def start_tool(args)
      routed = @models&.restricted? && %w[look act].include?(args.first) && !@replay
      @sources = routed ? path("screen.jpg.sources") : nil
      @pi_env["WRANGLE_AGENT_SOURCES"] = @sources ? "1" : nil
      if @sources
        FileUtils.rm_f(path("screen.jpg"))
        File.write(@sources, "", perm: 0o600)
      end
      super.tap { @source_owner = @tell_tool }
    end

    def tool_done(id, run, stdout, stderr, report, code, tell = nil)
      return super unless @sources && @run.equal?(run)

      unless @source_owner.equal?(tell)
        forget_tool(tell)
        return to_pi(type: "extension_ui_response", id:, cancelled: true)
      end

      owned = @sources
      if working? && !safe_sources?(stdout, report, code)
        FileUtils.rm_f(path("screen.jpg"))
        @uncertain = @withheld = true
        stdout = withheld_result(code, report, fixed_failure(stderr))
        stderr = ""
      end
      super
    ensure
      if owned
        @withheld = false
        FileUtils.rm_f(owned)
        @sources = @source_owner = nil
      end
    end

    # Never forward a line merely because it starts like one of our own: it can contain page text.
    def withheld_result(code, report, failure)
      reason = case code
               when 2 then "Blocked: this step was refused. Do not try another way."
               when 5 then failure || "Could not confirm the step. Check what happened before continuing."
               when AgentTool::PAUSED then "Paused before the next step. Follow the user's correction."
               when AgentTool::UNFOUND then "Nothing was clicked. Look again; specify which match."
               when AgentTool::ASK then "Waiting for permission."
               when 1 then "Step failed. Check what happened before continuing."
               else "The source could not be verified. Do not repeat any step."
               end
      count = report.each_line.count do |line|
        JSON.parse(line)["ran"]
      rescue JSON::ParserError
        false
      end
      done = " Already done, do not do again: the first #{count} steps of this call." if count.positive?
      "No picture available. #{reason}#{done}"
    end

    def safe_sources?(stdout, report, code)
      return true unless @models&.restricted?

      groups = File.readlines(@sources).map { JSON.parse(_1) }
      # Map before all? so a later source is routed even if an earlier one was unreadable.
      return false unless groups.map { valid_group?(_1) }.all?
      return false if File.exist?(path("screen.jpg")) && groups.empty?
      return false if stdout.lines.count { _1.start_with?("shot ") } > groups.size

      # A later step can fail before its own capture, leaving an older JPEG and fresh, unbound text.
      completed = report.each_line.count { JSON.parse(_1).key?("ran") }
      groups.any? && completed + (code&.zero? ? 0 : 1) <= groups.size
    rescue JSON::ParserError, SystemCallError
      false
    end

    def valid_group?(group)
      return false unless group.is_a?(Array) && group.size == 3

      group.map { valid_source?(_1) }.all? && group.uniq.one?
    end

    def valid_source?(source)
      return false unless source.is_a?(Array) && source.size == 3 && source.all?(String)

      app, bundle, site = source
      return false if app.empty? || bundle.empty?

      route_for([app, bundle], @run.said, site:)
      !@models.site_rules? || !AgentSite.browser?(app, bundle) || AgentModels::SITE.match?(site.delete_suffix("."))
    end
  end

  # Only the broker may release a prompt, correction or tool reply. Changing models is an acknowledgement
  # barrier, not a fire-and-forget command: the previous provider must never see a restricted result.
  module AgentRouting
    include AgentSources

    private

    def to_pi(message)
      return super unless @models && outbound?(message)
      return unless working?

      if @models.restricted?
        @run.ran.each do |entry|
          site = entry.dig("step", "action") == "open" ? :opening : entry["site"]
          route_for([entry["app"], entry["bundle"]], @run.said, site:)
        end
      end
      @original_prompt = message if message[:type] == "prompt"
      (@outbox ||= []) << message
      route_live
      release_messages
    end

    def outbound?(message)
      %w[prompt steer].include?(message[:type]) || (message[:type] == "extension_ui_response" && message[:value])
    end

    def release_messages
      return if @switch || !working?

      # The front page may have changed while pi was looking up a provider or checking its credentials.
      route_live
      wanted = @restricted || @usual
      return switch_command("get_state") if (@usual || @show_model) && !@default && !@restricted
      return switch_command("set_model", wanted) if wanted && wanted != @selected

      announce_model if @show_model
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
      else
        selection_failed(target)
      end
      release_messages
    end

    def selection_failed(target)
      if target && target == @pick && !@restricted
        emit("unavailable", text: @pick)
        raise DriverError, "That model is unavailable. Back to Automatic for the next request."
      end
      return fallback if target && fallback?

      raise DriverError, "Cannot use agent model #{target || @usual}. Nothing else was sent."
    end

    def pi_failed = failed(@failure || model_failure || "pi failed")

    def model_failure
      name = @restricted || @override
      "Could not use agent model #{name}." if name
    end

    def fallback?
      !@override && !@restricted && @usual && @default && @usual != @default && @acts.zero? && @run.ran.empty? &&
        @corrections.zero? && !@repaired && !@held && !@asked && working?
    end

    def fallback
      @usual = @default
      text = "The chosen model is unavailable. Using pi’s default."
      @protocol ? emit("step", text:) : warn(text)
    end

    def settle(data)
      if @message&.dig("stopReason") == "error" && fallback? && !data["aborted"]
        fallback
        @message = nil
        return to_pi(@original_prompt)
      end
      @failure ||= model_failure if @message&.dig("stopReason") == "error"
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

      if data["type"] == "response" && data["command"] == "prompt" && !data["success"]
        if fallback?
          fallback
          return to_pi(@original_prompt)
        end
        @failure ||= model_failure
      end

      super
    end
  end
end
