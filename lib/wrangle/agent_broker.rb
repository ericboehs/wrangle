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
    STOP_REPEAT = "The same step failed twice. Do not repeat it; report the failure or choose a different match."

    private

    def app_event(data)
      case data["type"]
      when "answer" then app_answer(data)
      when "hold" then hold(true)
      when "resume" then hold(false)
      when "say" then steer(data["text"].to_s.strip)
      when "stop" then stop("Stopped")
      end
    end

    # The usual path can wait with its approval. A prepared click owns a live child: a separate hold
    # would retire the question or interrupt the press, so send the two instructions together.
    def app_answer(data)
      id = data["id"]
      yes = data["yes"] == true
      return answered(id, yes) unless yes && data["holdAfter"] == true && @asked && @asked[:id] == id

      if @asked[:tell]
        answer_prepared(true, hold_after: true)
        hold(true, notify: false)
      else
        hold(true)
        answered(id, true)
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

      return repeat_refused(data) if repeated_failure?(args)

      Sealed.unchanged!
      @acts = @acts.to_i + 1 if %w[act draw].include?(args.first)
      @uncertain = true if args.first == "draw"
      outputs = start_tool(args)
      Thread.new(data["id"], @run, @tool, @tell_tool) do |id, run, tool, tell|
        result = finished(outputs, tool) { |question| @queue << [:prepared, [run, tell, question]] }
        @queue << [:tool, [id, run, *result, tell]]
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
  end

  # A question on the report pipe is answered directly, without an extension round trip.
  module AgentBroker
    private

    def finished(outputs, tool)
      texts = outputs.map do |io|
        Thread.new do
          if io.equal?(outputs.last) && block_given?
            io.each_line.with_object(+"") do |line, report|
              question = parse_line(line.force_encoding(Encoding::UTF_8).scrub)["prepared"]
              question ? yield(question) : report << line
            end
          else
            io.read.force_encoding(Encoding::UTF_8).scrub
          end
        end
      end.map(&:value)
      outputs.each(&:close)
      [*texts, tool.value.exitstatus]
    end

    def prepared_question(run, tell, question)
      return unless @run.equal?(run) && @tell_tool.equal?(tell)
      return tell_tool("no") unless working? && @asks && !@held && !@asked

      @asked = { id: (@asks_made = @asks_made.to_i + 1), tell:, digest: question.fetch("digest"),
                 until: clock + [@wait, 60].min }
      Thread.new(@asked[:id]) { |id| sleep [@wait, 60].min and @queue << [:timeout, id] }
      put_question(question.fetch("question"), question.fetch("detail"))
    end

    def click_feedback(report)
      proof, ran = report.lines.last(2).map { parse_line(_1) }
      return unless proof&.fetch("observed_step", false) == true && ran&.dig("ran", "changed") == true

      step = ran.dig("ran", "step")
      return unless step && step["action"] == "click" && (step.keys - %w[action says wait]).empty?

      "Clicked “#{AgentGuard.visible(step.fetch("says"))}”" if step["says"].is_a?(String)
    end

    def report_click(report, code)
      return unless @protocol && code&.zero? && !@held && !@withheld

      text = click_feedback(report)
      emit("step", text:) if text
    end

    # A speech hold cancels an outstanding prepared click, even if speech turns out to be noise.
    def hold(held, notify: true)
      @held = held
      @run&.invalidate_terminal if held
      # A hold is not a refusal. Retire the id before the shortcut answer can arrive.
      @asked = nil if held && @asked&.dig(:tell)
      tell_tool(held ? "hold" : "resume") if notify
      held ? File.write(path("hold"), "", perm: 0o600) : FileUtils.rm_f(path("hold"))
    end

    def answer_prepared(yes, hold_after: false)
      question = @asked
      @asked = nil
      return unless @tell_tool.equal?(question[:tell])

      approved = yes && working? && !@held && clock < question[:until]
      @run.no! unless approved
      command = hold_after ? "yes-and-hold" : "yes"
      tell_tool(approved ? "#{command} #{question[:digest]}" : "no")
    end
  end

  module AgentBroker
    private

    def repeat_refused(data)
      to_pi(type: "extension_ui_response", id: data["id"],
            value: JSON.generate(stdout: STOP_REPEAT, stderr: "", code: 2))
    end

    def repeated_failure?(args)
      # Nor does it count what failed before the user said something about it.
      if @failure_run != [@run, @corrections]
        @failure_run = [@run, @corrections]
        @failures = Hash.new(0)
      end
      @attempt = args.first == "act" && args[1].to_s.downcase.split.join(" ")
      @attempt && @failures[@attempt] >= 2
    end

    def fixed_failure(stderr)
      ["what is under the pointer changed; nothing was clicked", "you moved the mouse; nothing was clicked",
       "cannot verify what receives the click over those words; nothing was clicked",
       "what has that name is not visible; nothing was clicked"].find { stderr.chomp == _1 }
    end

    def record_failure(code, stderr)
      attempt = @attempt
      @attempt = nil
      return unless attempt

      # Something else worked, such as a scroll: the same words may be on the screen now.
      if code&.zero?
        @failures.clear
        return
      end
      return if [AgentTool::ASK, AgentTool::PAUSED].include?(code)

      emit("problem", text: fixed_failure(stderr) || "Step failed (exit #{code.to_i}).") if @protocol
      (@failures[attempt] += 1) >= 2
    end

    # tell: the stdin of the tool that ended, if one was started.
    def tool_done(id, run, stdout, stderr, report, code, tell = nil)
      run.learn(report)
      @asked = nil if tell && @asked&.dig(:tell).equal?(tell)
      forget_tool(tell)
      return to_pi(type: "extension_ui_response", id:, cancelled: true) unless working? && @run.equal?(run)

      stdout = "#{stdout}\n#{STOP_REPEAT}" if record_failure(code, stderr)
      report_click(report, code)
      # For pi to put the question and go on from there; the yes stays here.
      pending = run.pending&.slice("from", "question", "detail", "done")
      if pending && @withheld
        pending = pending.merge("question" => "Allow?", "detail" => "the proposed step", "done" => "")
      end
      @uncertain = true unless code&.zero? && !pending
      done = final_steps(run) if @final_act && !@uncertain
      @completion = done
      to_pi(type: "extension_ui_response", id:,
            value: JSON.generate({ stdout:, stderr:, code:, pending:, done: }.compact))
    end

    def pi_env(draws:)
      { "WRANGLE_AGENT_SHOT" => path("screen.jpg"), "WRANGLE_AGENT_DIR" => @dir,
        "WRANGLE_AGENT_DRAWS" => draws ? "1" : "0" }
    end

    def routing_front
      front = @front.call
      @models&.restricted? && Array(front).first.to_s.empty? ? @front.call : front
    end

    def terminal_model(override)
      @models = AgentModels.load
      extend AgentRouting

      @acts = @corrections = 0
      choose_model(override)
    end

    def choose_model(override)
      @override = override
      return override unless @models.restricted? || @models.model || @pick

      if override && !AgentModels::MODEL.match?(override)
        raise DriverError, "Cannot use #{override} with voice.json. Give the full provider/model name."
      end

      @usual = override || @models.model
      nil
    end
  end

  # Finishing a proven action locally, without a further answer from the model.
  module AgentCompletion
    private

    # The model's final flag is only a hint. Account for every clause and every proven step, in order.
    # Labels in the reply come from the spoken clause, never from the page or the model.
    def final_steps(run)
      return if @repaired || @held || @asked || @uncertain || @corrections != 0 || run.pending || run.refused?
      return unless run.observed.positive? && run.observed == run.ran.size

      complete_order(run)
    rescue StandardError
      # The action already ran. If its optional summary fails, let the model read the original result.
      nil
    end

    def order_clauses(words)
      clauses = words.split(/,? (?:and then|then|and) /i, -1)
      match = words.match(/\A(scroll (?:up|down)) in ([\p{L}\d .-]{1,41})\z/i) if clauses.one?
      match ? ["open #{match[2]}", match[1]] : clauses
    end

    def scroll_in_place?(ran)
      return true unless ran.any? { _1.dig("step", "action") == "wheel" }
      # A change without a recorded receiving app is not proof of scrolling that app.
      return !ran.first["app"].to_s.empty? if ran.one?

      ran.size == 2 && ran.first.dig("step", "action") == "open" &&
        ran.first.dig("step", "app")&.casecmp?(ran.last["app"])
    end

    def complete_order(run)
      words = run.said.delete_suffix(".").sub(/\A(?:(?:can|could|would) you )?(?:please )?/i, "")
      clauses = order_clauses(words)
      return unless clauses.size == run.ran.size && scroll_in_place?(run.ran)

      replies = clauses.zip(run.ran).map { |clause, entry| describe_step(clause, entry["step"]) }
      return unless replies.all?

      return if replies.size > 1 && replies.any? { _1.start_with?("playback") }

      first = replies.first
      replies[0] = first[0].upcase + first[1..]
      "#{replies.join(", then ")}."
    end

    def describe_step(clause, step)
      case step["action"]
      when "click"
        return unless (step.keys - %w[action says wait]).empty?

        name = clause[/\A(?:click(?: on)?|tap|hit|press) (?:the )?([\p{L}\d -]{1,50})\z/i, 1]
        "clicked “#{name}”" if name&.casecmp?(step["says"])
      when "open" then describe_open(clause, step)
      when "wheel"
        direction = clause[/\Ascroll (up|down)\z/i, 1]&.downcase
        "scrolled #{direction}" if direction && step == ScrollPhrase.wheel(direction)
      when "type"
        text = clause[/\Atype ([\p{L}\d -]{1,120})\z/i, 1]
        "typed the text" if text && text == step["text"]
      when "play", "pause"
        player_state(clause, step)
      end
    end

    def describe_open(clause, step)
      name = clause[/\A(?:open|launch|switch to|go to) ([\p{L}\d .-]{1,60})\z/i, 1]
      return "opened #{name}" if !step["url"] && name&.casecmp?(step["app"])

      address = clause[%r{\A(?:open|go to) (https?://[a-z0-9.-]+(?::\d{1,5})?(?:/[a-z0-9./_-]*)?)\z}i, 1]
      "the address is in the browser" if address && address == step["url"] && !step["app"]
    end

    def player_state(clause, step)
      return unless clause.casecmp?([step["action"], step["app"]].compact.join(" "))

      step["action"] == "play" ? "playback is on" : "playback is paused"
    end
  end

  # Process and argument handling for a tool call.
  module AgentBroker
    include AgentCompletion

    private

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
