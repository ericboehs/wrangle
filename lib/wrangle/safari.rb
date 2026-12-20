# frozen_string_literal: true

require "securerandom"

require_relative "errors"
require_relative "fill_guard"
require_relative "jxa_bridge"
require_relative "pointer"
require_relative "observation"
require_relative "safari_capture"
require_relative "safari_gestures"
require_relative "safari_opening"
require_relative "tab_registry"
require_relative "safari_validation"
require_relative "timing"

module Wrangle
  # One scoped Safari window, observed with snapshot.js and mutated only through guarded DOM actions.
  #
  # Scope is the whole safety boundary: one window id, one tab position, one expected URL, and one
  # document epoch. Losing any of them ends the session rather than starting a search for a
  # replacement, because the window this session was given is the only window it was given.
  class Safari
    include SafariCapture
    include SafariGestures
    include SafariValidation
    include SafariOpening

    MAX_TEXT = 2000
    SETTLE_SECONDS = 5
    # How long the bridge gives Safari to show a new window (NEW_WINDOW_SECONDS in bridge.js), and
    # time to place it, hand focus back, and read where it landed. Both come on top of the page wait.
    NEW_WINDOW_SECONDS = 10
    OPEN_SLACK_SECONDS = 5
    ACTION_KINDS = %w[click fill select scroll wait key hover dialog drag].freeze
    # The keys a page may be offered. Each is something a person presses to submit, close, or move
    # through a list; none of them types text, and model output never names one that was not offered.
    KEYS = %w[Enter Escape ArrowDown ArrowUp].freeze
    # Page text is read in pages so one long article does not become one enormous reply.
    READ_LIMIT = 20_000
    BLOCKED = {
      "target" => "Target is gone, disabled, or no longer visible",
      "readonly" => "Target is read-only",
      "range" => "Target cannot select that text range",
      "offscreen" => "Target is outside the viewport; scroll to it first",
      "covered" => "Target is behind another element",
      "option" => "That option is not selectable on this control",
      "key" => "That key is not one Wrangle presses",
      "dialog" => "The page never asked that confirm"
    }.freeze
    STATE_KEYS = %w[url title text actions scroll marker page_key guards].freeze
    # Kinds aimed at a particular element, and so checked against that element rather than the page.
    # Scrolling and waiting have no target, so only the page as a whole can speak for them.
    GUARDED = %w[click select fill hover key drag].freeze
    # Kinds that must name a node. A key may instead go to whatever already has the keyboard.
    NEEDS_NODE = %w[click select fill hover drag].freeze
    # Kinds that cannot navigate, so the next observation may not re-pin the document.
    STAYS = %w[scroll hover dialog drag].freeze
    # The parts of a click's guard, outermost first, and what each one moving means. A decision is
    # rejected when any of them stops matching, and which one it was decides whether the run should
    # wait, look again, or give up.
    MOVED = {
      "origin" => "The document was replaced",
      "route" => "The page navigated elsewhere",
      "view" => "The page scrolled or resized",
      "form" => "A field elsewhere on the page changed",
      "self" => "The target itself changed",
      "scope" => "The content around the target changed"
    }.freeze
    # Binding a new document and mutating one are verified against Safari; reads rely on the epoch.
    VERIFIED_OPS = %w[install act].freeze

    attr_reader :window_id, :tab_index, :mode, :epoch, :expected_url, :bounds

    class << self
      # Open a window this session owns. It is the only kind of window Wrangle will ever close.
      def open(url, display: nil, bounds: nil, restore_focus: true, **, &block)
        session = new(url: url, display: display, bounds: bounds, restore_focus: restore_focus, **)
        block ? use(session, &block) : session
      end

      # Take over a window that is already open, already signed in, and already where it was left.
      def attach(window_id:, url: nil, display: nil, bounds: nil, **, &block)
        session = new(window_id: window_id, url: url, display: display, bounds: bounds, **)
        block ? use(session, &block) : session
      end

      # Report Safari windows. Titles and URLs identify a tab to its owner, so they are opt-in.
      def windows(titles: false, bridge: nil)
        with_bridge(bridge) { |active| active.request("windows", titles: titles || nil).fetch("windows") }
      end

      # Report attached displays in AppleScript window coordinates.
      def displays(bridge: nil)
        with_bridge(bridge) { |active| active.request("displays").fetch("displays") }
      end

      private

      def use(session)
        yield session
      ensure
        session.close
      end

      def with_bridge(bridge)
        return yield bridge if bridge

        active = JxaBridge.new
        active.start
        begin
          yield active
        ensure
          active.close
        end
      end
    end

    # in_window: open a tab in that window (one another Wrangle session opened) instead of a window of
    # its own, for a lookup beside the page that session drives. The tab is this session's to close.
    # rubocop:disable-next Metrics/ParameterLists
    def initialize(url: nil, window_id: nil, display: nil, bounds: nil, bridge: nil, in_window: nil,
                   load_timeout: 15, restore_focus: true, allow_multiple_safari: false, timing: Timing)
      @attaching = !window_id.nil?
      @timing = timing
      @bridge = bridge || JxaBridge.new
      validate!(url, window_id, display, bounds)
      validate_tab!(in_window, display, bounds) unless in_window.nil?
      @mode = mode_for(in_window)
      @owned = !@attaching
      @closed = false
      @poisoned = nil
      @expect_navigation = false

      begin
        guard_single_safari(@bridge.start, allow_multiple_safari)
        info = open_scope(url, window_id, in_window, [display, bounds], restore_focus, load_timeout)
        @window_id = identifier(info["window_id"], "window_id")
        @tab_index = integer(info["tab_index"], "tab_index")
        @expected_url = info["url"] if info["url"].is_a?(String)
        @bounds = info["bounds"]
        install
      rescue StandardError
        shutdown(suppress: true)
        raise
      end
    end

    def owned? = @owned

    # Actions never happen in a window hidden behind others: each one raises its window and brings
    # Safari forward first. WRANGLE_RAISE=0 leaves windows where they are.
    def self.raise?(env = ENV) = env["WRANGLE_RAISE"] != "0"

    # Move the window this session opened. A window the user handed over stays where they put it,
    # and a lookup tab shares its window with the session that opened that window.
    def place(bounds)
      raise ArgumentError, "Only a window this session opened can be moved" unless @mode == "dedicated"
      unless bounds.is_a?(Array) && bounds.length == 4 && bounds.all?(Numeric)
        raise ArgumentError, "bounds must be [x, y, width, height]"
      end

      placed = @bridge.request("bounds", window_id: @window_id, bounds: bounds)
      @bounds = placed["bounds"]
      { "bounds" => @bounds }
    end

    # Return one snapshot.js observation of the scoped tab.
    def observe
      ensure_open
      deadline = now + SETTLE_SECONDS
      result = nil
      loop do
        result = page_request({ "op" => "observe" })
        if result["status"] == "epoch_lost"
          # Our own window may navigate and be rebound. A handed-over tab may not: if the user went
          # somewhere else, the session is over.
          unless own_page? || @expect_navigation
            poison(ScopeLost.new("The handed-over Safari tab replaced its document"))
          end
          result = install
        end
        break if result["status"] == "ok"
        raise StalePage, "The scoped Safari page did not settle" if now > deadline

        pause(0.05)
      end

      state = result["state"]
      unless state.is_a?(Hash) && STATE_KEYS.all? { |key| state.key?(key) }
        raise BridgeError, "The scoped Safari page returned an incomplete observation"
      end

      state["fingerprint"] = Observation.fingerprint(state)
      @expected_url = state["url"]
      @expect_navigation = false
      state
    end

    # Compare an observed decision with current page state, without mutating anything.
    def fresh?(page, action = nil) = moved(page, action).nil?

    # Why a decision went stale, or nil if it did not.
    #
    # Naming the difference is the difference between a transcript saying the page moved and one
    # saying what moved, and only the second can be acted on. A calendar streaming its prices in, a
    # field elsewhere being rewritten by an autocomplete, and a document being replaced all used to
    # read as the same line.
    def moved(page, action = nil)
      ensure_open
      # Anything aimed at a node is checked against that node. A fill used to fall through to the
      # whole-page marker, which compares the document title, every word of text, and the full list
      # of actions — so any banner, price, or result count arriving anywhere rejected a decision
      # about a search box that had not moved. The guard is both narrower and more to the point: it
      # asks whether this field is still this field.
      # A key with no node goes wherever the keyboard is, so like a scroll only the page can speak for it.
      unless action.is_a?(Hash) && GUARDED.include?(action["kind"]) &&
             !(action["kind"] == "key" && action["node"].nil?)
        result = page_request({ "op" => "marker" })
        return "The page is still loading" unless result["status"] == "ok"

        return result["marker"] == page["marker"] ? nil : "The page changed"
      end

      node = action["node"]
      return "The target was never observed" unless node.is_a?(Integer)

      result = page_request({ "op" => "guard", "node" => node })
      return "The page is still loading" unless result["status"] == "ok"

      live = result["guard"]
      observed = [page["page_key"], page["guards"][node.to_s]]
      live, observed = [live, observed].map { FillGuard.overwritten(_1) } if action["kind"] == "fill"
      difference(live, observed)
    end

    # Which part of the guard stopped matching. The parts are checked outermost first, because a
    # replaced document explains every other difference and reporting the innermost one would send a
    # reader looking at the wrong thing.
    def difference(live, observed)
      return nil if live == observed

      live_key, live_guard = live
      key, guard = observed
      return "The target is gone" if live_guard.nil? || guard.nil?
      return "The page changed" unless [live_key, key, live_guard, guard].all?(Hash)

      part = MOVED.keys.find { |name| (live_key[name] || live_guard[name]) != (key[name] || guard[name]) }
      MOVED.fetch(part, "The page changed")
    end

    def refuse_stale(page, observed)
      why = moved(page, observed)
      raise StalePage, "#{why}. Observe again." if why
    end

    # Execute exactly one observed action in the scoped tab.
    def act(action, page, text: nil, select_range: nil, direction: nil, amount: nil)
      ensure_open
      observed = Observation.require_observed(action, page)
      kind = observed["kind"]
      validate_scroll_amount!(kind, amount) unless amount.nil?
      validate_action!(observed, kind, text, select_range)

      raise ArgumentError, "--direction requires a drag" if direction && kind != "drag"

      refuse_stale(page, observed)

      if kind == "wait"
        pause(0.1)
        return { "executed" => observed["id"] }
      end

      result = dispatch_action(observed, text, select_range, direction, amount)

      case result["status"]
      when "executed"
        # A click can navigate. Let exactly the next observation re-pin the document.
        @expect_navigation = select_range.nil? && !STAYS.include?(kind)
        details = select_range ? result.slice("selected_length", "selected_text") : {}
        details.merge("executed" => observed["id"], "selected_range" => select_range).compact
      when "blocked"
        # Four different situations reach here, and a caller who cannot tell them apart cannot fix
        # any of them: gone, read-only, scrolled away, or sitting under something else.
        raise StalePage, "#{BLOCKED.fetch(result["reason"], "Target is not actionable")}. Observe again."
      when "epoch_lost"
        # The epoch is checked before anything is dispatched, so nothing was mutated.
        raise StalePage, "The document changed before execution. Observe again."
      else
        poison(DeliveryUnknown.new("Safari reported #{result["status"].inspect} for a dispatched action"))
      end
    end

    # Close only a window this session opened. An attached window is always left alone.
    def close
      return if @closed

      shutdown(suppress: false)
    end

    private

    def now = @timing.now
    def pause(seconds) = @timing.sleep(seconds)

    # safaridriver leaves extra Safari processes behind, and window ids are only unique within one.
    def guard_single_safari(ping, allowed)
      instances = ping.is_a?(Hash) ? ping["safari_instances"] : nil
      return unless instances.is_a?(Integer) && instances > 1 && !allowed

      raise Error, "#{instances} Safari processes are running, so window ids are ambiguous. " \
                   "Quit the extra instances or pass allow_multiple_safari: true."
    end

    def install
      epoch = SecureRandom.hex(8)
      result = page_request({ "op" => "install" }, epoch: epoch)
      @epoch = epoch if result["status"] == "ok"
      result
    end

    def scope
      built = { "window_id" => @window_id, "mode" => @mode, "tab_index" => @tab_index }
      extra = extra_tabs
      built["extra_tabs"] = extra if extra.positive?
      built["url"] = @expected_url if @mode == "attach" && !@expect_navigation && @expected_url
      built
    end

    def page_request(request, epoch: nil)
      # Binding a document or changing one is worth the extra Apple Events; a read is guarded by the epoch.
      # An action is delivered to a window the user can see: the bridge brings it forward first.
      request["allow_drag"] = true if ENV["WRANGLE_DRAG"] == "1" && %w[observe install marker].include?(request["op"])
      input = request["op"] == "act" || request["drag"]
      bound = input && Safari.raise? ? scope.merge("raise" => true) : scope
      @bridge.evaluate(bound, request.merge("epoch" => epoch || @epoch),
                       verify: VERIFIED_OPS.include?(request["op"]))
    rescue BridgeCallError => e
      poison(ScopeLost.new(e.message)) if e.scope?
      raise
    end

    # A dispatched action with no reply is resolved by reading its nonce, never by repeating it.
    def resolve_delivery(nonce, error)
      poison(DeliveryUnknown.new("The bridge died while an action was in flight"), cause: error) unless @bridge.running?

      probe = begin
        page_request({ "op" => "probe" })
      rescue Error => e
        poison(DeliveryUnknown.new("The action's outcome could not be read back"), cause: e)
      end

      unless probe["status"] == "ok"
        poison(DeliveryUnknown.new("The document changed while an action was in flight"), cause: error)
      end

      record = probe["act"]
      raise Error, "Safari never executed the action" unless record.is_a?(Hash) && record["nonce"] == nonce
      return { "status" => "executed" } if record["phase"] == "finished"

      poison(DeliveryUnknown.new("An action started without confirming completion"), cause: error)
    end

    def poison(error, cause: nil)
      @poisoned ||= error
      raise error, cause: cause
    end

    def ensure_open
      raise Error, "This Wrangle session is closed" if @closed
      raise @poisoned if @poisoned
    end

    def shutdown(suppress:)
      return if @closed

      @closed = true
      error = nil
      release_page
      # A session that may have mutated the page cannot describe what it would be closing.
      if @owned && @window_id && !@poisoned.is_a?(DeliveryUnknown)
        begin
          close_owned
        rescue BridgeCallError => e
          # The window is gone or no longer exclusively ours. Leaving it open is the right outcome.
          error = e unless e.scope?
        rescue StandardError => e
          error = e
        end
      end
      forget_tab
      @bridge.close
      raise error if error && !suppress
    end

    def deliver(request, nonce)
      page_request(request)
    rescue ScopeLost, DeliveryUnknown
      raise
    rescue BridgeError => e
      resolve_delivery(nonce, e)
    end

    def act_request(observed, nonce, text)
      request = { "op" => "act", "action" => observed, "nonce" => nonce }
      request["smooth"] = true if observed["kind"] == "scroll" && Pointer.enabled?
      request["text"] = text if observed["kind"] == "fill"
      # Only a window this session opened may follow a link in place rather than in a new tab.
      request["same_tab"] = true if own_page?
      request
    end

    # A lent tab gets its own dialogs back. Best effort: a page that has moved on has nothing to restore.
    def release_page
      return unless @mode == "attach" && @epoch && @poisoned.nil? && @bridge.running?

      page_request({ "op" => "release" })
    rescue StandardError
      nil
    end

    def integer(value, name)
      raise BridgeError, "The bridge returned no #{name}" unless value.is_a?(Integer)

      value
    end

    # A window id is an integer under Apple Events. A CDP target names itself with a string, and only
    # the bridge knows which of the two it hands back, so the bridge is asked.
    def identifier?(value)
      value.is_a?(Integer) ||
        (value.is_a?(String) && !value.strip.empty? && @bridge.respond_to?(:window_ids_are_strings?) &&
         @bridge.window_ids_are_strings?)
    end

    def identifier(value, name)
      raise BridgeError, "The bridge returned no #{name}" unless identifier?(value)

      value
    end
  end
end
