# frozen_string_literal: true

require "securerandom"

require_relative "desktop_session_server"
require_relative "event_log"
require_relative "macos_driver"
require_relative "provider_factory"
require_relative "scope_registry"

module Wrangle
  # Selects one exact application window and owns one bounded AX → choice → policy → action loop.
  # The outer agent supplies a natural goal once; low-level refs and proposals never cross this API.
  class DesktopTask
    DEFAULT_STEPS = 8
    MAX_STEPS = 8

    # The live session server, kept so an in-process caller can resolve a parked approval.
    attr_reader :server

    def initialize(driver: MacOSDriver.new, provider: nil, registry: nil, log: nil)
      @driver = driver
      @provider = provider
      @registry = registry
      @log = log
      @driver_owned = true
    end

    FLAGS = %i[teach no_skill vision planner allow].freeze

    # `flags`: teach (record a skill), no_skill (ignore saved skills), vision (show the decider a
    # numbered screenshot alongside the candidates), planner ("openai[:model]": a frontier model
    # splits the goal into legs and rescues the fast decider when it stalls).
    # With `socket_path`, a consequential stop keeps this process serving that socket until the bound
    # approval resolves or its TTL elapses; `on_ready` receives the task result once it accepts
    # connections. Without it, the parked session stays live on `server` for an in-process caller.
    # rubocop:disable-next Metrics/ParameterLists, Metrics/AbcSize
    def run(app:, goal:, literals: {}, steps: DEFAULT_STEPS, min_confidence: 0.5,
            concurrency: "exclusive", provider_options: {}, socket_path: nil, on_ready: nil, **flags)
      check_flags!(flags)
      app = app.to_s.strip
      goal = goal.to_s.strip
      raise ArgumentError, "A macOS application name is required" if app.empty?
      raise ArgumentError, "A desktop task goal is required" if goal.empty?

      budget = Integer(steps)
      raise ArgumentError, "Desktop task budget must be between 1 and #{MAX_STEPS}" unless
        budget.between?(1, MAX_STEPS)

      provider = @provider || ProviderFactory.build(provider_options)
      window = select_window(app)
      scope = @driver.attach(window_id: window.fetch("id"), app: window.fetch("app_name"))
      log = @log || EventLog.new(session: "task-#{SecureRandom.hex(6)}")
      @server = DesktopSessionServer.new(
        socket_path, { "concurrency" => concurrency }, driver: @driver, scope:, registry: @registry,
                                                       log:, provider:
      )
      @driver_owned = false
      result = @server.run_task(
        { "goal" => goal, "literals" => literals, "steps" => budget, "min_confidence" => min_confidence }
          .merge(flag_request(flags))
      )
      return result unless socket_path && @server.parked_approval?

      @server.serve_parked_approval(ready: -> { on_ready&.call(result) })
      result
    ensure
      @driver.close if @driver_owned
    end

    private

    def flag_request(flags)
      { "teach" => flags.fetch(:teach, false), "no_skill" => flags.fetch(:no_skill, false),
        "vision" => flags.fetch(:vision, false), "planner" => flags[:planner], "allow" => Array(flags[:allow]) }
    end

    def check_flags!(flags)
      unknown = flags.keys - FLAGS
      raise ArgumentError, "Unknown desktop task option #{unknown.first}" unless unknown.empty?
    end

    def select_window(app)
      windows = @driver.windows(app:, titles: true)
      raise ScopeLost, "No visible #{app} window is available" if windows.empty?
      return windows.first if windows.one?

      focused = windows.select { |window| window["focused"] == true }
      return focused.first if focused.one?

      raise ScopeLost, "More than one #{app} window is visible and none is uniquely focused"
    end
  end
end
