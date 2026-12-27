# frozen_string_literal: true

module Wrangle
  # Wrangle Voice on a Linux desktop (Hyprland): the Mac app's push-to-toggle behaviour (voice/Sources), for plain
  # requests. A tap of its key listens, the next sends what was heard to `wrangle do`, previewed first. A risky plan
  # asks (a tap is yes, Esc or 8 seconds is no); anything else runs at once, only in the window that was in front.
  # Esc cancels at any point. One thread handles every event in turn; recordings, previews and runs are jobs whose
  # results come back as events, and a result from a job that was cancelled meanwhile is dropped.
  class LinuxVoice
    LONGEST = 60      # a forgotten microphone is closed, and what it heard dropped
    CONFIRM = 8       # seconds a question waits
    DONE = 4          # seconds a result stays
    FAILED = 7
    NOT_UNDERSTOOD = 2
    NOTHING_IN_FRONT = "No window is in front; only Super shortcuts work here."
    # A tap this soon after a question was meant for what came before it (to talk again), not as a yes.
    SETTLE = 0.6

    THREAD_JOB = ->(work) { Thread.new(&work) }
    THREAD_TIMER = ->(seconds, fire) { Thread.new { sleep(seconds) || fire.call } }

    attr_reader :state

    # settings: chord (the key, for the hints), dry (preview only) and heard (text instead of the microphone).
    def initialize(hud:, ears:, escape:, desktop:, runner:, settings: {}, job: THREAD_JOB, timer: THREAD_TIMER,
                   clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
      @hud = hud
      @ears = ears
      @escape = escape
      @desktop = desktop
      @runner = runner
      @chord = settings.fetch(:chord, "ctrl+alt+space")
      @dry = settings[:dry]
      @heard = settings[:heard]
      @job = job
      @timer = timer
      @clock = clock
      @queue = Queue.new
      @state = :idle
      @ticket = 0
      @timeout = 0
    end

    def post(*event) = @queue << event

    # Every event in turn, until :quit.
    def run
      loop do
        event = @queue.pop
        break if event.first == :quit

        handle(*event)
      end
    ensure
      stop
    end

    # What is waiting, for tests.
    def drain
      handle(*@queue.pop) until @queue.empty?
    end

    def handle(event, *)
      case event
      when :toggle then press
      when :escape, :stop then stop
      when :timeout then expire(*)
      when :result then result(*)
      end
    end

    def keys = @chord.split("+").map(&:capitalize).join("+")

    private

    def press
      case @state
      when :idle then listen
      when :listening then submit
      when :confirming then confirm
      else stop # a tap while it works stops it
      end
    end

    def confirm
      return if @clock.call < @deadline - CONFIRM + SETTLE

      @clock.call < @deadline ? execute(@plan, @front) : stop
    end

    def listen
      @state = :listening
      escape_on
      @hud.show(:listening, "Listening…", hint: "Tap #{keys} to send  ·  esc to cancel")
      later(LONGEST)
      @ears.record unless @heard
    rescue Error => e
      finish(e.message, :failure)
    end

    # The request is for the window in front at this tap, not for one that comes up while it is transcribed. With
    # none there (nil), only Super chords are taken, which are the desktop's.
    def submit
      front = @desktop.front

      @state = :running
      cancel_timer
      escape_off
      @hud.show(:working, "Hearing…")
      @hearing = true
      start(:heard, front) { @heard || @ears.heard }
    rescue Error => e
      refuse(e.message)
    end

    # Nothing is sent, and the recording is dropped.
    def refuse(message)
      @ears.cancel unless @heard
    rescue Error
      nil
    ensure
      finish(message, :failure)
    end

    def heard(front, text)
      @hearing = false
      request = Spoken.request(text)
      return finish("") if Spoken.filler?(request)

      target = DeviceRequest.read(request)
      return finish(target.message, :failure) if target

      return finish(gone(front), :failure) unless front?(front)

      @hud.show(:working, request)
      start(:previewed, request, front) { @runner.call([request, "--front", "--dry-run"]) }
    end

    def previewed(request, front, (output, status))
      if status == NOT_UNDERSTOOD
        return finish("#{output}\nOn Linux it does plain requests only for now (new tab, click Save, " \
                      "open github.com); the agent is not here yet.", :failure)
      end
      return finish(output, :failure) unless status.zero?

      plan = VoicePlan.new(request:, batch: output, app: name(front), window: front || {})
      return finish(NOTHING_IN_FRONT, :failure) unless front || plan.desktop_only?

      return finish("Dry run, would:\n#{plan.summary}") if @dry
      return execute(plan, front) unless plan.risky?

      ask(plan, front)
    rescue ArgumentError => e
      finish(e.message, :failure)
    end

    def ask(plan, front)
      @state = :confirming
      @plan = plan
      @front = front
      @deadline = @clock.call + CONFIRM
      escape_on
      @hud.show(:ask, plan.summary, detail: "In #{plan.app}", hint: "Tap #{keys} to do it  ·  esc to cancel")
      later(CONFIRM)
    end

    def execute(plan, front)
      @state = :running
      cancel_timer
      escape_off
      # A click reads the screen, and a scroll compares pictures of it: the panel must not be in them.
      plan.looks? ? @hud.hide(wait: true) : @hud.show(:working, plan.request, detail: "Running…")
      # The run is pinned to that window: `wrangle do` checks it is still in front before its first step.
      start(:ran, plan) do |ticket|
        next [gone(front), 1] unless front?(front)

        @runner.call([plan.request, "--front", "--window", front ? front["address"] : Hyprland::EMPTY],
                     expected: plan.batch, live: -> { ticket == @ticket })
      end
    end

    def front?(window) = @desktop.front&.fetch("address") == window&.fetch("address")

    def gone(front)
      return "A window came to the front; nothing was sent" unless front

      "#{name(front)} is no longer in front; nothing was sent"
    end

    def ran(plan, (output, status))
      status.zero? ? finish(plan.report(output)) : finish(output, :failure)
    end

    # The first line is the heading, anything after it the detail.
    def finish(message, style = :done)
      cancel_timer
      escape_off
      @state = :idle
      @hearing = false
      @ticket += 1
      return @hud.hide if message.to_s.strip.empty?

      heading, detail = message.to_s.strip.split("\n", 2)
      heading = heading.delete_prefix("✓ ") if style == :done
      @hud.show(style, heading, detail: detail.to_s)
      later(style == :done ? DONE : FAILED)
    end

    # The ticket moves on first, so a run about to start sees it was stopped.
    def stop
      @ticket += 1
      @ears.cancel if (@state == :listening || @hearing) && !@heard
      @runner.stop if @state == :running
      finish("")
    rescue Error
      finish("")
    end

    def expire(token)
      return unless token == @timeout

      @state == :idle ? @hud.hide : stop
    end

    # A job: its result comes back as an event, unless the session has moved on meanwhile.
    def start(kind, *context, &work)
      ticket = @ticket += 1
      @job.call(lambda do
        value = begin
          work.call(ticket)
        rescue Error, SystemCallError => e
          e
        end
        post(:result, ticket, kind, context, value)
      end)
    end

    def result(ticket, kind, context, value)
      return unless ticket == @ticket
      return finish(value.message, :failure) if value.is_a?(Exception)

      send(kind, *context, value)
    rescue Error => e
      finish(e.message, :failure)
    end

    def later(seconds)
      token = @timeout += 1
      @timer.call(seconds, -> { post(:timeout, token) })
    end

    def cancel_timer = @timeout += 1

    # Esc is bound only while it means something, so it reaches the app the rest of the time.
    def escape_on = @escape.bind
    def escape_off = @escape.unbind

    # The app as people call it: com.mitchellh.ghostty is Ghostty.
    def name(front)
      return "the empty workspace" unless front

      word = front["class"].to_s.split(".").last.to_s
      word.empty? ? front["title"].to_s : word[0].upcase + word[1..]
    end
  end
end
