# frozen_string_literal: true

require "json"
require "open3"
require "securerandom"
require_relative "agent_record"
require_relative "agent_tool_replay"

module Wrangle
  # The helper's report is private. Drain stdout and stderr even when an answer is cancelled.
  module ClickPipes
    private

    def with_click_pipes(command)
      reader, writer = IO.pipe
      Open3.popen3(*command, 4 => writer) do |input, output, errors, child|
        writer.close
        out = drain_click(output)
        err = drain_click(errors)
        begin
          yield reader, input, child, out, err
        ensure
          input.close
          [out, err].each(&:join)
        end
      end
    ensure
      reader&.close
      writer&.close
    end

    def drain_click(io) = Thread.new { io.read.force_encoding(Encoding::UTF_8).scrub }
  end

  # `wrangle agent-tool act REQUEST [--from N]`, which the agent's extension runs: the batch is checked whole, then
  # carried out one checked step at a time. A risky step stops the call before it runs, with a question for
  # `wrangle agent` (AgentRun); after a yes the extension calls again from that step, so a step already done never runs
  # twice. Only `wrangle agent` gives the yes, bound to the digest of that one step; the model only ever sets REQUEST.
  class AgentTool
    include ClickPipes

    # How the Mac tool ends the line of a step that showed nothing (VNCBatchReport.nothingChanged).
    NOTHING_CHANGED = ", but nothing on the screen changed"
    ASK = 4
    CHECKABLE = %w[click choose key type].freeze
    # Not a failure: the user is speaking. Told apart from 0 so no later step runs.
    PAUSED = 6
    # From this-mac: the words are nowhere on the screen, or in several places. Nothing was clicked.
    UNFOUND = 7
    # From this-mac: a player's button was pressed, and nothing shows whether that worked.
    UNCONFIRMED = 9

    def initialize(run: AgentRun.received, shot: ENV.fetch("WRANGLE_AGENT_SHOT"),
                   guard: -> { AgentGuard.new(input: TerminalLine.method(:read)) },
                   mac: ->(args) { Open3.capture3(VncTool.binary, *args) })
      @run = run
      @shot = shot
      @guard = guard
      @mac = mac
    end

    def run(request, from = nil)
      Pointer.show_here
      @request = request
      pending = take_pending(from)
      index = from || 0
      guard = @guard.call
      plan = guard.checked(request, from: index, selected: pending&.fetch("selected", nil))
      approved = still_approved(guard, plan.first, index, pending)
      last = index + plan.size
      loop do
        status = step(guard, plan.first, index, approved)
        index += 1
        return status if !status.zero? || index == last
        return look_first(index) if unsure?(plan.first.step)

        approved = nil
        guard, plan = following(plan, index)
      end
    rescue AgentGuard::Refused => e
      warn e.message
      2
    end

    # The reasons on the Mac tool's last question line, or nil. Only the last counts: a page cannot add one.
    def self.asked(err)
      line = err.to_s.lines.grep(/\AAsks?: /).last&.chomp
      return unless line
      return [line.delete_prefix("Ask: ").strip] if line.start_with?("Ask: ")

      reasons = JSON.parse(line.delete_prefix("Asks: "))
      reasons if reasons.is_a?(Array) && reasons.any? && reasons.all?(String)
    rescue JSON::ParserError
      nil
    end

    private

    # The original app is still pinned too. It must not receive what was meant for the newly opened one.
    def following(plan, index)
      step = plan.first.step
      guard = @guard.call
      rest = guard.checked(@request, from: index, selected: plan[1].selected)
      if step["action"] == "open" && !step["url"] && %w[wheel key].include?(rest.first.step["action"]) &&
         !step["app"].casecmp?(rest.first.app)
        refuse("the app just opened is no longer in front")
      end
      [guard, rest]
    end

    # Nonzero stops the call: a question, a pause or a failure. Zero carries on with the next step. `approved`: the
    # reasons the user said yes to for this step, or nil. The Mac tool's checks run all the same: a yes waives only
    # a question it asks with exactly one of those reasons, never what it always refuses.
    def step(guard, checked, index, approved)
      return paused(index) if @run.held?
      return changed(index) if changed?(guard, checked, index)
      return before_asking(guard, checked, index) if checked.asks.any? && !approved

      err, status, asked = answered(guard, checked, approved)
      follow_menu(checked.step, status.exitstatus, err)
      # Nothing was sent when it asks, and what the user is saying may change the request.
      return paused(index) if asked && @run.held?
      return ask(guard, checked, index, (checked.asks + still_open(approved, asked) + asked).uniq) if asked

      if status.success?
        opened(checked.step)
        return 0
      end

      not_done(checked.step, err, status.exitstatus)
    end

    # Runs the step. An item of a menu that the user's own words name needs no question: the step runs again with
    # that very reason waived, so another item under the pointer by then is still asked about.
    def answered(guard, checked, approved)
      waived = Array(approved)
      loop do
        err, status = mac(guard, checked, waived)
        asked = status.exitstatus == ASK && self.class.asked(err)
        named = asked && (asked - waived).any? && asked.all? { waived.include?(_1) || guard.names_pick?(_1, checked) }
        return [err, status, asked] if !named || @run.held?

        waived += asked
      end
    end

    # The reasons already said yes to, for the next question. An item of a menu that has gone is not one any more.
    def still_open(approved, asked)
      asked.grep(AgentMenus::PICK).any? ? Array(approved).grep_v(AgentMenus::PICK) : Array(approved)
    end

    # After a right click the next click may pick in a menu that a page draws, which nothing but this tells the Mac
    # tool. One that failed may have been sent all the same.
    def follow_menu(step, code, err)
      return @run.menu = false if step["key"] == "Escape" && @out.to_s.include?("the menu is closed")
      return unless %w[click open].include?(step["action"])

      if step["button"] == "right"
        # This refusal is before mouse-down. Keep any earlier menu, but don't invent one for the next click.
        return if code == 5 && err.chomp == "what is under the pointer changed; nothing was clicked"

        @run.menu = true unless [ASK, UNFOUND].include?(code)
      elsif code&.zero?
        @run.menu = false
      end
    end

    def after_right_click(checked)
      @run.menu && checked.step["action"] == "click" ? ["--after-right-click"] : []
    end

    # A click on a name the user said may be a press without the mouse. All the Mac tool's checks run then too, and what
    # it is not sure of goes to the mouse. Never after a yes or a right click, which are for the click they were for.
    def said(guard, checked, waive)
      return [] unless waive.empty? && !@run.menu && guard.said_click?(checked)

      # Some apps take a press and do nothing: the mouse has the next try.
      @run.unproven == name(checked) ? [] : ["--said"]
    end

    def name(checked) = checked.step["says"].to_s.downcase.split.join(" ")

    # The guard's reasons alone would leave the Mac tool's to be asked one at a time, a yes each: its checks run
    # first with --check-only, which sends nothing, so the user is asked once about all of them.
    def before_asking(guard, checked, index)
      # Only a click, a key or typing has checks of the Mac tool's own; an address has the guard's reasons alone.
      return ask(guard, checked, index, checked.asks) unless CHECKABLE.include?(checked.step["action"])

      if preparable?(checked.step)
        result = prepare_click(guard, checked, index)
        if result == :changed
          return paused(index) if @run.held?

          # Ask again via the ordinary check, never reuse the first yes or prepare a second time.
          guard = @guard.call
          checked = guard.checked(@request, from: index, selected: checked.selected).first
          return declined unless preparable?(checked.step) && checked.asks.any?

          return check_before_asking(guard, checked, index)
        end
        return result if result
      end
      check_before_asking(guard, checked, index)
    end

    def check_before_asking(guard, checked, index)
      out, err, status = tool(guard.look + guard.strict(checked) + after_right_click(checked) +
                              ["--check-only", "--batch", JSON.generate([checked.step])])
      found = status.success? ? [] : (status.exitstatus == ASK && self.class.asked(err))
      return ask(guard, checked, index, (checked.asks + found).uniq) if found

      $stdout.print(out)
      not_done(checked.step, err, status.exitstatus)
    end

    def preparable?(step)
      @run.can_prepare? && !@run.menu && step["action"] == "click" && (step.keys - %w[action says wait]).empty?
    end

    def preparation_args(guard, checked)
      args = guard.look + guard.strict(checked) + ["--prepare-click", "--batch", JSON.generate([checked.step])]
      args += ["--shot", @shot] unless @shot.to_s.empty?
      args << "--tell-site" if tell_site?(checked)
      args
    end

    # Only a failure before the private handshake can take the ordinary check-only route.
    def prepare_click(guard, checked, index)
      with_click_pipes(prepared_command(guard, checked)) do |reader, input, child, out, err|
        unless (line = reader.gets)
          found = completed_check(child.value, out.value, err.value)
          return ask(guard, checked, index, checked.asks | found) if found

          return nil
        end
        token, reasons = JSON.parse(line.force_encoding(Encoding::UTF_8))
        unless approve_click?(guard, checked, index, reasons)
          # Close this child's input before waiting out speech and checking again.
          return @run.take_waited ? :changed : declined
        end

        release_click(input, child, token)
        @run.playback_pending = false if reader.gets == "not pressed\n"
        finish_click(checked, out.value, err.value, child.value)
      end
    rescue Errno::EPIPE
      refuse("the prepared click ended; do not retry")
    end

    # The helper can finish the ordinary check without a stable element to keep.
    def completed_check(status, out, err)
      return self.class.asked(err) if status.exitstatus == ASK

      [] if status.success? && out.lines.last == "step 1 nothing to ask; not sent\n"
    end

    def prepared_command(guard, checked) = [VncTool.binary, *preparation_args(guard, checked)]

    def declined
      warn "Not approved. Nothing was clicked. Do not try another way."
      2
    end

    def release_click(input, child, token)
      @run.last_all = nil
      @run.use_up_clear
      # If either process disappears after go, the broker must not retry an uncertain press.
      @run.playback_pending = true
      input.puts("go #{token}")
      input.flush
      until child.join(0.01)
        input.close if @run.interrupted?
      end
    end

    def approve_click?(guard, checked, index, found)
      reasons = checked.asks | found
      pending = question_for(guard, checked, index, reasons)
      return false if @run.interrupted? || !@run.confirm_click?(pending)

      fresh = @guard.call
      step = fresh.checked(@request, from: index, selected: checked.selected).first
      return false unless step.asks == checked.asks

      digest = pending.fetch(:digest)
      approved?(fresh, step, index, pending.transform_keys(&:to_s).merge("yes" => digest)) && !@run.interrupted?
    end

    def finish_click(checked, out, err, status)
      @out, err, status = observation(checked, out, err, status)
      $stdout.print(@out)
      # These exact refusals, like follow_menu's, are only possible before mouse-down.
      changed = status.exitstatus == 5 && err.chomp == "what is under the pointer changed; nothing was clicked"
      changed ||= status.exitstatus == ASK && self.class.asked(err)
      @run.playback_pending = false if changed || status.success? || status.exitstatus == UNFOUND
      return :changed if changed
      return 0 if status.success?

      not_done(checked.step, err, status.exitstatus)
    end

    # The Mac tool failed or refused: say why, and give the call's exit status, never zero.
    def not_done(step, err, code)
      warn(err)
      how_to_choose(step) if code == UNFOUND && step["action"] == "click"
      # 4 means a question is waiting; with no Ask line there is none, so it is a plain failure.
      code.nil? || code == ASK ? 1 : code
    end

    # With no language set, as in an app that `open` started, its words arrive marked as plain ASCII.
    def tool(args)
      out, err, status = @mac.call(args)
      [*[out, err].map { _1.to_s.dup.force_encoding(Encoding::UTF_8).scrub }, status]
    end

    def mac(guard, checked, approved)
      once = %w[play pause seek mute unmute volume choose].include?(checked.step["action"])
      @run.playback_pending = true if once
      begin
        err, status = send_step(guard, checked, approved)
      rescue SystemCallError
        @run.playback_pending = false if once # It never started.
        raise
      end
      # Killed (128 and up, or no status) it may have pressed too. Any other failure came before the press.
      code = status.exitstatus
      # A plain click can resolve to the focused watch page's transport in the Mac tool.
      @run.playback_pending = true if code == UNCONFIRMED
      @run.playback_pending = false if once && code && code != UNCONFIRMED && code < 128
      [err, status]
    end

    def send_step(guard, checked, approved)
      waive = Array(approved).flat_map { ["--allow-ask", _1] }
      batch = ["--batch", JSON.generate([checked.step])]
      batch += ["--shot", @shot] if @shot && !@shot.empty?
      said = said(guard, checked, waive)
      args = guard.look + guard.strict(checked) + waive + after_right_click(checked) + said + batch
      args += ["--require-site", @require_site] if @require_site
      args += ["--require-input", checked.terminal.token] if checked.terminal&.token
      out, err, status = dispatch(checked, args)
      $stdout.print(out)
      # The names of icons are the page's own words: never taken for what the tool says of a step.
      @out = out.gsub(/^icons .*$/, "")
      @run.unproven = name(checked) if said.any? && @out.include?(NOTHING_CHANGED)
      [err, status]
    end

    # A plan is checked several times. Spend a search only on dispatch, and remember only a successful Command-A.
    def dispatch(checked, args)
      @run.last_all = nil
      @run.use_up_clear if checked.clear_text || %w[click choose open].include?(checked.step["action"])
      @run.count_search if checked.asks.empty? && checked.step["url"]&.include?("?")
      tool(args).tap do |_, _, status|
        @run.last_all = [checked.app, checked.bundle] if status.success? && checked.step["key"] == "super+a"
      end
    end

    def how_to_choose(step)
      says = %("#{step["says"]}")
      puts "Nothing was clicked. If several places say it, name the card or row: click #{says} for \"its own " \
           "words\". Only when no words tell them apart, give the number listed: click the second #{says} (or first, " \
           "third, 4th, last). If none does, click fewer of its words, exactly as the picture shows them."
    end

    # A question and its yes last for one call only: whatever happens, both are gone afterwards.
    def take_pending(from)
      refuse("the last press was not confirmed; report it and stop") if @run.playback_pending
      pending = @run.take_pending
      return unless from
      return pending if pending && pending["from"] == from

      refuse("nothing was asked about step #{from + 1}")
    end

    # What the yes covers, or nil when nothing was asked.
    def still_approved(guard, step, index, pending)
      return unless pending
      return pending["reasons"] if approved?(guard, step, index, pending)

      refuse("the screen changed since you asked; nothing was done")
    end

    # The yes must be for this digest, and must cover every reason the guard now has about the step.
    def approved?(guard, step, index, pending)
      reasons = pending["reasons"]
      return false unless reasons.is_a?(Array) && (step.asks - reasons).empty?

      digest = guard.digest(step, index, pending["nonce"], reasons)
      pending["digest"] == digest && pending["yes"] == digest
    end

    def ask(guard, step, index, reasons)
      @run.ask(question_for(guard, step, index, reasons))
      ASK
    end

    def question_for(guard, step, index, reasons)
      reasons |= [AgentClipboard::REPLACE_ALL] if step.clear_text
      question, detail = AgentGuard.question(step, reasons)
      refuse("too long to show the user in full; tell them to do it by hand") unless question
      nonce = SecureRandom.hex(16)
      { from: index, nonce:, digest: guard.digest(step, index, nonce, reasons), reasons:,
        selected: step.selected, question:, detail:, done: done(index) }
    end

    # While it waited the user may have gone to another window: a yes was for the one before.
    def changed?(guard, checked, index)
      @run.take_waited && guard.digest(checked, index, "") != @guard.call.digest(checked, index, "")
    end

    def changed(index)
      puts "Paused before step #{index + 1}: the window changed while the user spoke. That step and the rest were " \
           "not done; look again before going on. #{done(index)}".strip
      PAUSED
    end

    def paused(index)
      puts "Paused before step #{index + 1}: the user is speaking. That step and the rest were not done; " \
           "follow what they say next. #{done(index)}".strip
      PAUSED
    end

    # The default "browser" handed the address on, and nothing shows yet where it opened (Browsers.unsure in Swift).
    def unsure?(step) = step["url"] && @out.to_s.include?("ok, but it may still open in another app")

    def opened(step)
      @guard.call.pin_browser if step["url"] && !step["app"] && !unsure?(step)
    end

    def look_first(index)
      puts "Stopped before step #{index + 1}: look where the address opened, then go on. #{done(index)}"
      0
    end

    # The steps of this request that already ran, so the model does not run them again.
    def done(index)
      return "" if index.zero?

      steps = Instant.new(here: true, watch: AgentGuard::WATCH).steps(@request).first(index).map { AgentGuard.visible(AgentGuard.words(_1)) }
      "Already done, do not do again: #{steps.join("; ")}."
    end

    def refuse(reason)
      raise AgentGuard::Refused, "Blocked: #{reason}. Do not try to get around this. Tell the user what to do by hand."
    end
  end
end

Wrangle::AgentTool.prepend(Wrangle::AgentRecord)
Wrangle::AgentTool.prepend(Wrangle::AgentToolReplay)
