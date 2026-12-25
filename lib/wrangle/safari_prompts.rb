# frozen_string_literal: true

require_relative "macos_helper"
require_relative "swift_tool"

module Wrangle
  # Reads and answers what Safari itself asks in one window, such as "Do you want to allow downloads on …?". That is no
  # part of the page, so the page's JavaScript knows nothing of it (macos/safari_prompt.swift reads Accessibility).
  # Never in the way: while the reader is being compiled, or when it fails, there is no prompt to be seen, and `note`
  # says so once.
  class SafariPrompts
    SCRIPT = File.expand_path("macos/safari_prompt.swift", __dir__)
    TIMEOUT = 5
    # After a failure ordinary work goes on without looking for this long, so that a hung app costs it little.
    REST = 30
    # Safari does not answer for a moment while it loads a page or brings up its prompt: that alone is no failure.
    BUSY = "unreadable"
    MOST_BUSY = 5
    # Refusing needs nobody's yes. Everything else does, whatever it is called and in whatever language.
    REFUSALS = ["Cancel", "Don’t Allow", "Don't Allow", "Stay on Page"].freeze

    # Only for the Safari on this Mac that Apple Events drive.
    def self.for(options)
      new if ["", "jxa"].include?(options["backend"].to_s) && SwiftTool.available?
    end

    def self.refusal?(prompt, button)
      REFUSALS.include?(button) || (button == "Close" && prompt["buttons"] == ["Close"])
    end

    # The first use of a new version compiles the reader, which takes seconds: that happens beside the session's start.
    def initialize(helper: nil, clock: Timing)
      @clock = clock
      @helper = helper
      return if helper

      @building = Thread.new { build }
      @building.report_on_exception = false
    end

    # What Safari asks in that window, or nil.
    def look(window_id)
      return if resting? || !ready?

      prompt = @helper.request("look", window: Integer(window_id))["prompt"]
      @busy = 0
      prompt if prompt.is_a?(Hash)
    rescue DriverError, Unsupported => e
      rest(e)
    end

    # Presses the button once, if that very prompt is still there. :gone when the prompt then went away.
    def press(window_id, prompt, button)
      @helper.request("press", window: Integer(window_id), prompt:, button:)["gone"] == true ? :gone : :unclear
    end

    # Once: why prompts can't be seen.
    def note
      @note.tap { @note = nil }
    end

    def close
      @building&.kill
      @helper&.close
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

    def resting? = !@until.nil? && @clock.now < @until

    def rest(error)
      @busy = @busy.to_i + 1
      return if error.is_a?(DriverRefusal) && error.code == BUSY && @busy < MOST_BUSY

      @until = @clock.now + REST
      why = error.message.sub(/\A[a-z_]+: /, "")
      @note = "Safari's own questions, such as whether to allow a download, can't be seen: #{why}" unless @noted
      @noted = true
      nil
    end
  end
end
