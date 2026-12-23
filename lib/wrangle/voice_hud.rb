# frozen_string_literal: true

require "json"
require "open3"
require "timeout"

module Wrangle
  # The voice panel on Linux: a layer-shell surface of wrangle's own (lib/wrangle/linux/voice_hud.py, GTK 4 and
  # gtk4-layer-shell, which Omarchy ships). Never a notification: those cover the screen that click by name reads.
  # It never takes the keyboard and lets clicks through. Told what to show one JSON line at a time.
  class VoiceHud
    SCRIPT = File.expand_path("linux/voice_hud.py", __dir__)
    LAYER_SHELL = %w[/usr/lib /usr/lib64 /usr/lib/x86_64-linux-gnu /usr/lib/aarch64-linux-gnu]
                  .map { File.join(_1, "libgtk4-layer-shell.so") }.freeze
    SETUP = "install gtk4-layer-shell and python-gobject (on Arch: pacman -S gtk4-layer-shell python-gobject)"

    def self.library = LAYER_SHELL.find { File.exist?(_1) }

    # For `wrangle doctor`: [state, note]. Asks Python, as the panel will.
    def self.check(python: "python3")
      return ["off", "#{SETUP}; it needs libgtk4-layer-shell.so"] unless library

      probe = 'import gi; gi.require_version("Gtk", "4.0"); gi.require_version("Gtk4LayerShell", "1.0")'
      _, status = Open3.capture2e(python, "-c", probe)
      status.success? ? ["ok", "GTK 4 layer shell"] : ["off", SETUP]
    rescue SystemCallError
      ["off", "#{python} is not installed"]
    end

    attr_reader :problem

    def initialize(levels: nil, python: "python3", log: File::NULL, library: self.class.library)
      @library = library
      @levels = levels
      @python = python
      @log = log
      @shown = 0
      @input = @output = @thread = nil
    end

    # True once it can show; otherwise #problem says why, and the app goes on without a panel.
    def start # rubocop:disable Naming/PredicateMethod -- it starts the panel; the answer is secondary
      @problem = launch
      @problem.nil?
    end

    def running? = @thread&.alive? || false

    # style: listening, working, ask, done, failure.
    def show(style, title, detail: "", hint: "")
      say(show: { style:, title:, detail:, hint: })
    end

    # With wait, returns once the panel is off the screen, so a picture taken next does not hold it.
    def hide(wait: false)
      id = @shown += 1
      say(hide: id)
      return unless wait && running?

      Timeout.timeout(1) { loop { break if @output.gets.to_s.strip == "hidden #{id}" } }
    rescue Timeout::Error, IOError
      nil
    end

    def close
      @input&.close
      @thread&.join(2) || (Process.kill("TERM", @thread.pid) if @thread)
    rescue IOError, SystemCallError
      nil
    end

    private

    def launch
      return "no panel: #{SETUP}" unless @library

      args = [@python, SCRIPT, *(["--levels", @levels] if @levels)]
      @input, @output, @thread = Open3.popen2({ "LD_PRELOAD" => @library }, *args, err: [@log, "a"])
      "the panel did not start; see #{@log}" unless Timeout.timeout(10) { @output.gets.to_s.strip == "ready" }
    rescue Timeout::Error, SystemCallError => e
      "the panel did not start: #{e.message}"
    end

    def say(message)
      return unless running?

      @input.puts(JSON.generate(message))
      @input.flush
    rescue IOError, SystemCallError
      nil
    end
  end
end
