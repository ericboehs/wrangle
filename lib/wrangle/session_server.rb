# frozen_string_literal: true

require "fileutils"
require "json"
require "socket"

require_relative "pointer"
require_relative "session_shots"
require_relative "bridges"
require_relative "run_loop"
require_relative "safari"
require_relative "secret_copy"
require_relative "secret_redacting"
require_relative "session_batch"
require_relative "session_report"
require_relative "skill_run"
require_relative "socket_watch"
require_relative "timing"

module Wrangle
  # A Safari session that outlives a single command.
  #
  # An agent working through a shell gets one process per command, but a browser session is only
  # useful if it persists between them. This holds one `Wrangle::Safari` open behind a Unix socket so
  # `observe`, `act`, and `act` again are three commands against the same window.
  #
  # Everything it returns is shaped for a reader who has to decide what to do next: what changed, what
  # is now available, and — when something failed — whether the failure is worth retrying.
  class SessionServer
    include SessionBatch
    include SessionReport
    include SessionShots
    include SecretCopy

    # Polling for a page to stop moving, which is the server's own business: the run loop asks it to
    # settle and says for how long, but never how.
    STEADY_POLL = 0.05
    SETTLE_POLL = 0.3
    STABLE_ROUNDS = 2
    # A click that navigates changes nothing for the first few hundred milliseconds. Without a floor,
    # two identical reads arrive before the browser has begun and the page is declared settled, which
    # reports a working action as "nothing changed" — worse than saying nothing at all.
    QUIET_FLOOR = 1.5

    def self.socket_path(name)
      File.join(ENV["WRANGLE_HOME"] || File.join(Dir.home, ".wrangle"), "#{name}.sock")
    end

    def self.run(socket_path, options)
      new(socket_path, options).run
    end

    # `session` is injectable so the protocol, the diffing, and the refusal shapes can be tested
    # against a fake bridge instead of a browser.
    def initialize(socket_path, options, session: nil, jev: nil, timing: Timing)
      @socket_path = socket_path
      @options = options
      @session = session
      @jev = jev
      @timing = timing
      @page = nil
      @acted = 0
      @history = []
    end

    def run
      FileUtils.mkdir_p(File.dirname(@socket_path))
      FileUtils.rm_f(@socket_path)
      @session ||= start_session
      @watch = SocketWatch.new(@socket_path, interval: @options.fetch("socket_check", SocketWatch::INTERVAL))
      serve
    ensure
      shutdown
    end

    # What the run loop is allowed to ask for. It decides what should happen; everything that reads
    # or changes the page lives here, so there is one file to read when asking what Wrangle can do to
    # a window.
    attr_reader :page

    # Proposes, and does nothing else. Acting on the proposal is a separate, explicit request.
    def decide(request)
      page = current
      chooser = decider(request)
      started = now
      questions = chooser.questions(page)
      answer = asked(request, chooser.state(page, @history), questions)
      choice = chooser.resolve(answer, page)

      { "operation" => choice.operation, "action" => choice.label, "kind" => choice.action&.fetch("kind"),
        "confidence" => choice.confidence, "target_confidence" => choice.target_confidence,
        "decided_in_ms" => ((now - started) * 1000).round, "executed" => false,
        "model" => answer["model"], "input_tokens" => answer.dig("usage", "input_tokens"),
        "choice" => choice }
    end

    # Asks Jev, and watches the page while it thinks.
    #
    # Proving a page has stopped moving takes two looks a couple of hundred milliseconds apart, and
    # Jev takes about 380ms to answer. Those used to be paid one after the other, which is why the
    # settle was worth skipping and why it was in fact skipped for months. Run together the looks are
    # free: they fit inside a wait the step was making anyway.
    #
    # None of this changes what the decision is about. The answer belongs to `page`, the snapshot it
    # was asked about, and the guard at act time still has the last word on whether it may be used.
    # What the watching buys is a fresh observation sitting ready the moment the answer lands, so a
    # decision the page outran costs one more request instead of a read on top of it.
    def asked(request, state, questions)
      @watched = nil
      thinking = Thread.new { SecretRedacting.wrap(jev(request), vault).ask(state: state, questions: questions) }
      thinking.report_on_exception = false
      watch(thinking)
      thinking.value
    ensure
      thinking&.kill
    end

    # Stops at the first pair of reads that agree: once the page has held still there is nothing
    # further to learn, and Apple Events are not free even when nobody is waiting on them.
    def watch(thinking)
      seen = @page && @page["fingerprint"]
      while thinking.alive?
        pause(STEADY_POLL)
        break unless thinking.alive?

        looked = @session.observe
        # Stamped with the number of actions taken. A read is only ever worth promoting while that
        # number still holds: after a mutation it describes a page that no longer exists, and the one
        # way this could report the wrong thing is by outliving the page it was taken from.
        @watched = [@acted, looked]
        break if looked["fingerprint"] == seen

        seen = looked["fingerprint"]
      end
    rescue Error
      # A read that fails while the answer is still coming is not this step's problem to solve. The
      # guard, or the next read, will run into whatever is wrong and report it in its own terms.
      @watched = nil
    end

    # The run loop decides; this stays the only thing that touches the page, so there is one place to
    # read when asking what Wrangle is allowed to do to a window.
    def perform(choice, text)
      before = @page
      began = now
      @session.act(choice.action, @page, text: text)
      acted = now
      @acted += 1
      @page = @session.observe
      changed = before["fingerprint"] != @page["fingerprint"]
      @history << { "action" => choice.label, "kind" => choice.action["kind"], "text" => text,
                    "page_changed" => changed }
      { "executed" => true, "text" => text, "page_changed" => changed,
        "act_ms" => ((acted - began) * 1000).round, "read_ms" => ((now - acted) * 1000).round }
    end

    # Promotes the read taken while Jev was thinking, if nothing has been acted on since. A rejected
    # decision touches nothing, so that read is the same page a fresh one would return, a poll
    # sooner. A read from before an action is not, and is dropped rather than reused.
    def observe!
      acted, looked = @watched
      @watched = nil
      @page = (looked if looked && acted == @acted) || @session.observe
    end

    # A decision about a page that is still rendering is a decision thrown away: Jev answers in
    # ~350ms, and the freshness check then rejects it. Autocomplete menus and calendars settle in far
    # less than that, so a couple of cheap observations cost much less than the wasted call they avoid.
    # This is a budget, not a floor — a page that is already still returns immediately after one poll.
    def steady(budget)
      return @page unless budget.positive?

      deadline = now + budget
      loop do
        before = @page["fingerprint"]
        pause(STEADY_POLL)
        @page = @session.observe
        return @page if @page["fingerprint"] == before || now >= deadline
      end
    end

    # Three actions in a row that changed nothing is not progress, whatever the model believes — and
    # neither is clicking the same control three times while the page shuffles underneath. Both are
    # the same failure: the run is circling, and a human or the calling model should look at it.
    def stalled?
      recent = @history.last(3)
      return false unless recent.length == 3

      recent.none? { |entry| entry["page_changed"] || entry["kind"] == "wait" } ||
        (recent.map { |entry| entry["action"] }.uniq.one? && recent.none? { |e| e["kind"] == "wait" })
    end

    private

    def mcp? = @options["backend"].to_s == "mcp"

    def start_session
      Pointer.autostart
      raise ArgumentError, "The MCP backend cannot attach to an existing window" if mcp? && @options["window_id"]
      if @options["window_id"]
        return Safari.attach(window_id: @options["window_id"], display: @options["display"], timing: @timing,
                             bridge: Bridges.for(@options))
      end

      if @options["in_window"]
        return Safari.open(@options.fetch("url"), in_window: @options["in_window"], timing: @timing,
                                                  bridge: Bridges.for(@options))
      end

      Safari.open(@options.fetch("url"), display: @options["display"], bounds: @options["bounds"],
                                         timing: @timing, bridge: Bridges.for(@options))
    end

    def serve
      while (client = @watch.accept)
        line = client.gets
        next client.close unless line

        request = parse(line)
        client.puts(JSON.generate(dispatch(request)))
        client.close
        break if request["op"] == "close"
      end
    end

    def parse(line)
      JSON.parse(line)
    rescue JSON::ParserError
      { "op" => "bad" }
    end

    # Every reply leaves through the vault, so a secret on the page reaches the caller only as a
    # placeholder, whichever op carried it (an observation, page text, an act's diff, an error).
    def dispatch(request)
      vault.redact(answer(request))
    end

    def vault = (@vault ||= Secrets::Vault.new)

    def answer(request)
      { "ok" => true, "value" => handle(request) }
    rescue Wrangle::Error => e
      refusal(e.class.name.split("::").last, e.message, terminal: e.is_a?(ScopeLost) || e.is_a?(DeliveryUnknown))
    rescue ArgumentError => e
      refusal("ArgumentError", e.message, terminal: false)
    rescue StandardError => e
      # A bug is still a reply. The client is blocked on a socket read, so a server that dies here
      # hangs the caller forever instead of telling it anything — the session is suspect afterwards,
      # so this is terminal, but it is reported rather than silently fatal.
      refusal(e.class.name, "internal error: #{e.message} (#{e.backtrace&.first})", terminal: true)
    end

    def handle(request)
      case request["op"]
      when "status" then status
      when "observe" then observe(request["settle"].to_f)
      when "act" then act(request)
      when "steps" then steps(request)
      when "text" then request["full"] ? read_text(request) : { "text" => fresh_text(request) }
      when "screenshot" then screenshot(request)
      when "color" then color(request)
      when "place" then @session.place(request["bounds"])
      when "copy_secret" then copy_secret(request)
      when "decide" then decide(request)
      when "run" then run_goal(request)
      when "close" then { "closing" => true }
      else raise ArgumentError, "Unknown op #{request["op"].inspect}"
      end
    end

    # A refusal says what to do about itself. `retryable` is the difference between "look again" and
    # "this session is over", which is the single most useful bit for whoever is deciding next.
    def refusal(name, message, terminal:)
      {
        "ok" => false, "class" => name, "error" => message, "terminal" => terminal,
        "retryable" => !terminal,
        "hint" => if terminal
                    "This session cannot continue. Start a new one."
                  else
                    "Run `wrangle observe` and choose an action from the fresh list."
                  end
      }
    end

    def status
      {
        "pid" => Process.pid, "backend" => @options["backend"] || "jxa",
        "window_id" => @session.window_id, "mode" => @session.mode,
        "owned" => @session.owned?, "url" => @session.expected_url, "actions_taken" => @acted,
        "observed" => !@page.nil?
      }
    end

    def current
      @page || (@page = @session.observe)
    end

    # Reading text off a cached observation silently reports the page as it was before the last
    # navigation finished. Text is always read fresh.
    def fresh_text(request)
      settle = request["settle"].to_f
      @page = settle.positive? ? settled(settle, @page) : @session.observe
      @page["text"]
    end

    # The whole page, a page of it at a time. The viewport text an observation carries is what is on
    # screen; this is what a reader would get by scrolling all the way down.
    def read_text(request)
      fresh_text(request) if request["settle"].to_f.positive?
      @session.read(offset: Integer(request["offset"] || 0), limit: Integer(request["limit"] || Safari::READ_LIMIT))
    end

    def observe(settle)
      before = @page
      @page = settle.positive? ? settled(settle, before) : @session.observe
      describe(before, @page)
    end

    # Poll until the page stops changing, rather than sleeping a guessed number of seconds. Stability
    # only counts once the page has moved, or once the floor has passed with it sitting still.
    # When the caller has told us what they are waiting for, wait for exactly that and stop. Waiting
    # for a page to go quiet is a proxy; waiting for the text you need is the real thing, and a busy
    # page like a results list may never go quiet at all.
    def settled(timeout, baseline, expect = nil)
      page = @session.observe
      return page if arrived?(page, expect)

      deadline = now + timeout
      floor = now + [QUIET_FLOOR, timeout].min
      stable = 0
      moved = departed?(baseline, page)
      until now >= deadline || (stable >= STABLE_ROUNDS && (moved || now >= floor))
        pause(SETTLE_POLL)
        nxt = @session.observe
        stable = nxt["fingerprint"] == page["fingerprint"] ? stable + 1 : 0
        moved ||= departed?(baseline, nxt)
        page = nxt
        break if arrived?(page, expect)
      end
      page
    end

    def arrived?(page, expect)
      !expect.nil? && page["text"].match?(expect)
    end

    def departed?(baseline, page)
      !baseline.nil? && baseline["fingerprint"] != page["fingerprint"]
    end

    def perform_act(action, request, settle, expect = nil)
      before = @page
      range = request["select_range"]
      result = { "executed" => label(action), "kind" => action["kind"] }
      outcome = deliver(action, result, text: request["text"], select_range: range,
                                        direction: request["direction"], amount: request["amount"],
                                        files: requested_files(request))
      @acted += 1
      @page = settled(settle.to_f, before, expect)
      result.merge!(outcome.except("executed")) if outcome.is_a?(Hash)
      result["kind"] = "select_range" if range
      result
    end

    # Only a pre-delivery document guard can be retried, never a failed post-action observation.
    def deliver(action, result, **)
      @session.act(action, @page, **)
    rescue StalePage => e
      raise unless e.message.match?(/document was replaced/i)

      begin
        @page = @session.observe
        fresh = matching_action(action) if action["node"]
        raise e unless fresh

        result["retried"] = true
        @session.act(fresh, @page, **)
      rescue Wrangle::Error, ArgumentError
        raise e
      end
    end

    # --- deciding ----------------------------------------------------------------------------

    def decider(request)
      Decider.new(goal: request.fetch("goal"))
    end

    def jev(request)
      @jev ||= Jev.from_env(endpoint: request["endpoint"], model: request["model"])
    end

    # Host is only needed when a stored procedure might apply. An empty store, an explicit plan,
    # or --no-skill must not take an extra look before the loop.
    def skill_host(request, store)
      return if SkillRun.skip?(request, store)

      UiSkill.host_of(current["url"])
    end

    def skill_asker(request)
      lambda do |state, criteria, instructions|
        SkillChooser.ask_jev(jev(request), state, criteria, instructions)
      end
    end

    # No fixed pause anywhere. Waiting is an operation the model can choose when a control is missing
    # or results are still loading, so a page that updates instantly costs nothing.
    def run_goal(request)
      raise ArgumentError, "run needs execute: true to touch the page" unless request["execute"]

      expect = request["expect"] && Regexp.new(request["expect"], Regexp::IGNORECASE)
      store = SkillRun.store_for(request)
      prepared = SkillRun.prepare(
        request, store:, app: "Safari", host: skill_host(request, store), asker: skill_asker(request)
      )
      steps = RunLoop.new(self, prepared.request, expect, timing: @timing).run(prepared.plan)
      summary = summarise(prepared.request, steps, expect)
      SkillRun.complete(summary, prepared, store:, page: @page, teach: request["teach"])
    end

    def summarise(request, steps, expect)
      if steps.last&.fetch("operation", nil) == "RESTALE"
        steps << { "operation" => "HANDOFF", "confidence" => 0.0,
                   "action" => "The page kept moving faster than a decision could be made; look at " \
                               "it yourself and act by ref" }
      end
      proven = expect ? fresh_text(request).match?(expect) : nil
      { "goal" => request["goal"], "legs" => Array(request["plan"]).length,
        "steps" => steps, "stopped" => steps.last&.fetch("operation", nil),
        "expected" => expect&.source, "proven" => proven }
    end

    def now = @timing.now
    def pause(seconds) = @timing.sleep(seconds)

    def shutdown
      begin
        @session&.close
      rescue Wrangle::Error
        nil # A poisoned session refuses to close its window. That refusal is the correct outcome.
      end
      return unless @socket_path
      return @watch.release if @watch

      FileUtils.rm_f(@socket_path)
      FileUtils.rm_f("#{@socket_path}.pid")
    end
  end

  # Talks to a SessionServer over its socket. One request, one reply, one connection.
  class SessionClient
    START_POLL = 0.1

    def initialize(socket_path)
      @socket_path = socket_path
    end

    # Wait for a server that was just spawned to start answering. A server binds its socket only once
    # its window is open, so a slow start is not a failed one. A server that has exited never will
    # answer, so it is reported the moment it is gone instead of at the deadline. `server` is the
    # Process::Waiter that Process.detach returned for it.
    def await_start(server, within:)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + within
      until running?
        raise SessionStartError, "The session exited before it started (#{ending(server.value)})" unless server.alive?
        if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
          raise SessionStartError, "The session did not start within #{within} seconds, " \
                                   "and its server (pid #{server.pid}) is still running"
        end

        sleep START_POLL
      end
    end

    def running?
      File.socket?(@socket_path) && begin
        call("status")
        true
      rescue Wrangle::Error
        false
      end
    end

    def call(op, **params)
      socket = UNIXSocket.new(@socket_path)
      socket.puts(JSON.generate(params.merge(op: op)))
      reply = socket.gets
      raise BridgeError, "The wrangle session closed without replying" unless reply

      JSON.parse(reply)
    rescue Errno::EPIPE, Errno::ECONNRESET, Errno::ENOTCONN
      # The session was there when the connection opened and gone before it answered. Same outcome as
      # a reply that never came, and a caller should not have to know the difference at errno level —
      # macOS reports this as any of three errnos depending on how far the write got.
      raise BridgeError, "The wrangle session closed without replying"
    rescue Errno::ENOENT, Errno::ECONNREFUSED
      raise BridgeError, "No wrangle session at #{@socket_path}. Start one with `wrangle open <url>`."
    ensure
      socket&.close
    end

    private

    def ending(status)
      status.signaled? ? "killed by signal #{status.termsig}" : "exit status #{status.exitstatus}"
    end
  end
end
