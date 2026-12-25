# frozen_string_literal: true

require_relative "macos_helper"
require_relative "swift_tool"

module Wrangle
  # Reads and answers what Safari itself asks in one window, such as "Do you want to allow downloads on …?". That is no
  # part of the page, so the page's JavaScript knows nothing of it (macos/safari_prompt.swift reads Accessibility).
  # Never in the way: while the reader is being compiled, or when it fails, `look` says :unknown, and `note` says so
  # once.
  class SafariPrompts
    SCRIPT = File.expand_path("macos/safari_prompt.swift", __dir__)
    TIMEOUT = 8
    # After this many failures in a row, or one that will not pass by itself, ordinary work goes on without looking for
    # a while, so that a hung app costs it little.
    MOST_FAILURES = 5
    REST = 30
    # Safari does not answer for a moment while it loads a page or brings up its prompt.
    BUSY = "unreadable"
    # Refusing needs nobody's yes. Everything else does, whatever it is called and in whatever language.
    REFUSALS = ["Cancel", "Don’t Allow", "Don't Allow"].freeze

    # Only for the Safari on this Mac that Apple Events drive.
    def self.for(options)
      new if ["", "jxa"].include?(options["backend"].to_s) && SwiftTool.available?
    end

    # An alert may be about another window, the user's own, where even Cancel is theirs to press.
    def self.refusal?(prompt, button)
      return false if prompt["kind"] == "alert"

      REFUSALS.include?(button) || (button == "Close" && prompt["buttons"] == ["Close"] && prompt["complete"])
    end

    # The first use of a new version compiles the reader, which takes seconds: that happens beside the session's start.
    def initialize(helper: nil, clock: Timing)
      @clock = clock
      @helper = helper
      @failures = 0
      return if helper

      @building = Thread.new { build }
      @building.report_on_exception = false
    end

    # What Safari asks in that window, nil when nothing, or :unknown. `keen`: also while it rests after failures.
    def look(window_id, keen: false)
      return :unknown if resting? && !keen
      return preparing unless ready?

      prompt = once_more { @helper.request("look", window: Integer(window_id))["prompt"] }
      @failures = 0
      prompt if prompt.is_a?(Hash)
    rescue DriverError, Unsupported, SystemCallError => e
      failed(e)
    end

    # Presses the button once, if that very prompt is still there. :gone when the prompt then went away.
    def press(window_id, prompt, button)
      @helper.request("press", window: Integer(window_id), prompt:, button:)["gone"] == true ? :gone : :unclear
    end

    # Once: why prompts can't be seen.
    def note
      @note.tap { @note = nil }
    end

    # A first compile is let finish, or the next session would have to begin it again.
    def close
      @building&.join(TIMEOUT * 4)
      @helper&.close
    rescue DriverError, Unsupported, SystemCallError
      nil
    end

    private

    def build
      command = SwiftTool.command(SCRIPT)
      safe = MacOSHelper::SAFE_ENV.filter_map { |key| [key, ENV.fetch(key)] if ENV.key?(key) }.to_h
      MacOSHelper.new(command:, runner: MacOSHelper::ServerRunner.new(command:, environment: safe, timeout: TIMEOUT))
    end

    def ready?
      return true if @helper
      return false if @building.alive?

      @helper = @building.value
    end

    def preparing
      say("what reads them is still being prepared, for some seconds")
      :unknown
    end

    def once_more
      yield
    rescue DriverRefusal => e
      raise unless e.code == BUSY

      yield
    end

    def resting? = !@until.nil? && @clock.now < @until

    def failed(error)
      @failures += 1
      passing = error.is_a?(DriverRefusal) && error.code == BUSY && @failures < MOST_FAILURES
      @until = @clock.now + REST unless passing
      say(error.message.sub(/\A[a-z_]+: /, ""))
      :unknown
    end

    def say(why)
      return if (@said ||= []).include?(why)

      @said << why
      @note = "Safari's own questions, such as whether to allow a download, can't be seen: #{why}"
    end
  end
end
