# frozen_string_literal: true

require "json"

module Wrangle
  # What the guard goes by in one request of the agent: what the user said, the apps it may act in, whether text is
  # selected, the step asked about and the yes to it. `wrangle agent` keeps it in memory. It gives it to each tool it
  # starts over the tool's stdin, and learns what changed from the tool's descriptor 3: never through a file or a
  # variable, which pi, run by the same user, could write or see.
  class AgentRun
    REPORT = 3
    # Set for a tool that was started with both pipes.
    PIPES = "WRANGLE_AGENT_PIPES"

    attr_reader :recovery, :terminal, :said, :pins, :selected, :pending, :drawing, :asks, :menu, :unproven,
                :playback_pending, :searches, :last_all, :cleared, :ran, :observed
    attr_writer :approved
    attr_accessor :granted

    def self.for_request(front, said, asks)
      new(said:, pins: [front], asks:, recovery: (AgentRecovery.capture(front, said) if asks))
    end

    # pins: [name, bundle id] pairs. selected: "all", "text" or nil. asks: someone is there to say yes.
    # menu: the last click was a right click, so the next one may pick in a menu that a page draws.
    # unproven: the name last pressed without the mouse with nothing to show for it.
    def initialize(said: "", pins: [], selected: nil, pending: nil, approved: nil, asks: false, held: false,
                   menu: false, unproven: nil, playback_pending: false, searches: 0, last_all: nil, cleared: nil,
                   input: nil, report: nil, granted: [], terminal: nil, recovery: nil, replay: false) # rubocop:disable Metrics/ParameterLists
      @recovery = recovery
      @terminal = terminal
      @ran = []
      @observed = 0
      @refused = false
      @granted = granted
      @replay = replay
      @searches = searches
      @last_all = last_all
      @cleared = cleared
      @said = said
      @pins = pins
      @selected = selected
      @pending = pending
      @approved = approved
      @asks = asks
      @held = held
      @menu = menu
      @unproven = unproven
      @playback_pending = playback_pending
      @input = input
      @report = report
    end

    # In the tool: the run it was started for.
    def self.received = @received ||= receive

    def self.receive
      raise AgentGuard::Refused, "this is run by `wrangle agent` only" unless ENV.delete(PIPES) == "1"

      report = IO.for_fd(REPORT, "w")
      # Nothing the tool starts may hold it open.
      report.close_on_exec = true
      given = JSON.parse($stdin.gets.to_s.force_encoding(Encoding::UTF_8)).transform_keys(&:to_sym)
      new(**given, input: $stdin, report:)
    end
    private_class_method :receive

    # For the tool about to start. A question and its yes are for one call only, so both are gone afterwards.
    def hand_over(held:)
      line = JSON.generate(said:, pins:, selected:, pending:, approved: @approved, asks:, held:, menu:, unproven:,
                           playback_pending:, searches:, last_all:, cleared:, granted:, terminal:, recovery:,
                           replay: @replay)
      @pending = @approved = nil
      line
    end

    # What the tool reported. One that was killed may have left half a line.
    def learn(report)
      report.each_line do |line|
        change = JSON.parse(line)
        learn_fields(change)
        @observed += 1 if change["observed_step"] == true
        @pins += [change["pin"]] if change["pin"]
        @pending = change["pending"] if change.key?("pending")
        @ran << change["ran"] if change["ran"]
      rescue JSON::ParserError
        next
      end
    end

    def learn_fields(change)
      %w[searches last_all cleared selected drawing menu unproven playback_pending terminal recovery].each do |key|
        instance_variable_set("@#{key}", change[key]) if change.key?(key)
      end
    end

    # A correction counts as said.
    def correct(text)
      use_up_recovery
      invalidate_terminal
      @said += "\n#{text}"
    end

    # A hold or correction means the user's own keyboard may have changed the terminal line.
    def invalidate_terminal
      self.terminal = nil
    end

    def use_up_recovery
      return unless @recovery

      @recovery = nil
      tell(recovery: nil)
    end

    def replay? = @replay

    # The user said no to a question in this request.
    def refused? = @refused
    def no! = @refused = true

    def replay!
      @replay = true
    end

    # The agent goes on in place of the replay: approved addresses and its way of clicking no longer apply.
    def take_over
      @granted = []
      @replay = false
    end

    # In the tool, once for each step that surely succeeded.
    def record_ran(entry)
      @ran << entry
      tell(ran: entry)
    end

    def observed_step = tell(observed_step: true)

    def take_drawing
      @drawing.tap { @drawing = nil }
    end

    # In the tool, once: the step asked about, with the yes to it, if any.
    def take_pending
      pending = @pending&.merge("yes" => @approved)
      @pending = @approved = nil
      pending
    end

    # In the tool: whether the user has corrected what it was asked for, as `wrangle agent` tells it. While they speak
    # it waits to know: a noise or a "hmm" changes nothing. A correction stays one, and it counts as one too once
    # `wrangle agent` can no longer tell.
    def held?
      if @hold_after_click
        @held = true
        @hold_after_click = false
      end
      while !@corrected && @input&.wait_readable(@held ? nil : 0)
        case @input.gets&.strip
        when "hold"
          @held = @waited = true
          invalidate_terminal
        when "resume" then @held = false
        when "corrected", nil then @corrected = true
        end
      end
      @corrected || @held
    end

    # In the tool, once: whether it waited since the last call of this.
    def take_waited = @waited.tap { @waited = false }

    def pin(name, bundle)
      @pins += [[name, bundle]]
      tell(pin: [name, bundle])
    end

    def count_search
      @searches += 1
      tell(searches: @searches)
    end

    # Up to here in what he said, "select all, delete" is used up: it was pressed, or something was clicked or opened.
    def use_up_clear
      @cleared = @said.lines.size
      tell(cleared: @cleared)
    end

    def last_all=(app)
      return if @last_all == app

      @last_all = app
      tell(last_all: app)
    end

    def terminal=(state)
      return if @terminal == state

      @terminal = state
      tell(terminal: state)
    end

    def selected=(what)
      @selected = what
      tell(selected: what)
    end

    def menu=(open)
      return if @menu == open

      @menu = open
      tell(menu: open)
    end

    def unproven=(name)
      @unproven = name
      tell(unproven: name)
    end

    # A player press toggles. Until confirmed (or known not sent), even a new tool call must not retry it.
    def playback_pending=(pending)
      @playback_pending = pending
      tell(playback_pending: pending)
    end

    def interrupted?
      # A resume can arrive during revalidation or mouse-down. Only the matching deferred hold
      # makes it harmless; a correction, lost pipe or new hold still cancels the click.
      if @hold_after_click && @input.wait_readable(0)
        @hold_after_click = false
        @corrected = true unless @input.gets == "resume\n"
      end
      @held || @corrected || @input&.wait_readable(0)
    end

    def can_prepare? = @asks && @input && @report && !@replay

    # A live child owns the target. Never transfer this approval to the next act call.
    def confirm_click?(question)
      tell(prepared: question)
      return false unless @input.wait_readable(60)

      line = @input.gets
      @held = @waited = true if line == "hold\n"
      digest = question.fetch(:digest)
      @hold_after_click = line == "yes-and-hold #{digest}\n"
      @hold_after_click || line == "yes #{digest}\n"
    end

    def ask(pending)
      # As it will be when it comes back.
      @pending = JSON.parse(JSON.generate(pending))
      tell(pending:)
    end

    def draw(marks, avoid)
      @drawing = { "marks" => marks, "avoid" => avoid }
      tell(drawing: @drawing)
    end

    private

    # At once, so that it is known even if the tool is ended.
    def tell(change)
      @report&.puts(JSON.generate(change))
      @report&.flush
    end
  end
end
