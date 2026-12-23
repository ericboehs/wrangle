# frozen_string_literal: true

require "fileutils"
require "optparse"
require "shellwords"
require "socket"
require "timeout"

module Wrangle
  # `wrangle voice` on Linux: starts Wrangle Voice in the background, and `wrangle voice toggle`, which the user's
  # Hyprland key runs, taps it. The daemon listens on a socket in $XDG_RUNTIME_DIR/wrangle-voice.
  module LinuxVoiceCommand
    EXE = File.expand_path("../../exe/wrangle", __dir__)
    TAPS = %w[toggle escape stop].freeze
    DEFAULT_KEY = "ctrl+alt+space"

    module_function

    # Only in the user's own runtime directory: a shared one such as /tmp is not safe for its socket.
    def dir(env = ENV)
      base = env["XDG_RUNTIME_DIR"].to_s
      raise DriverUnavailable, "XDG_RUNTIME_DIR is not set; Wrangle Voice needs a desktop session" if base.empty?

      File.join(base, "wrangle-voice")
    end

    # Tests set @socket_path.
    def socket_path = @socket_path || File.join(dir, "control.sock")
    def log_path = File.join(ENV.fetch("XDG_STATE_HOME", File.expand_path("~/.local/state")), "wrangle/voice.log")

    def run(argv)
      options = { key: DEFAULT_KEY }
      parser = parser(options)
      parser.parse!(argv)
      command = argv.shift || "start"
      return warn(parser) || 2 unless argv.empty?

      case command
      when "start" then start(options)
      when *TAPS then tap(command, options)
      when "quit" then quit
      when "status" then status
      when "__serve" then serve(options)
      else warn(parser) || 2
      end
    rescue OptionParser::ParseError, ArgumentError, Error => e
      warn(e.is_a?(Error) ? "Wrangle Voice: #{e.message}" : e.message)
      e.is_a?(Error) ? 5 : 2
    end

    def parser(options)
      OptionParser.new do |p|
        p.banner = "usage: wrangle voice [start|toggle|escape|stop|status|quit] [options] (Linux: Hyprland)"
        p.separator "  start   in the background (the default); toggle: tap to talk, tap again to send"
        p.separator "  escape: cancel; stop: stop what it is doing; quit: end it"
        p.on("--key CHORD", "The key you bind to `wrangle voice toggle` (default #{DEFAULT_KEY})") do |v|
          options[:key] = v
        end
        p.on("--bind", "Bind the key in Hyprland until quit or restart (your config is not edited)") do
          options[:bind] = true
        end
        p.on("--heard TEXT", "Use TEXT instead of the microphone") { |v| options[:heard] = v }
        p.on("--dry-run", "Show steps without sending anything") { options[:dry] = true }
        p.on("--foreground", "Run here instead of in the background") { options[:foreground] = true }
      end
    end

    def running?
      UNIXSocket.open(socket_path, &:close)
      true
    rescue SystemCallError
      false
    end

    def status
      puts(running? ? "Wrangle Voice is running" : "Wrangle Voice is not running")
      running? ? 0 : 1
    end

    def start(options)
      if running? || LinuxVoiceDaemon.starting?
        puts "Wrangle Voice is already running. Stop it with: wrangle voice quit"
        return 0
      end
      return serve(options) if options[:foreground]
      return warn("Wrangle Voice did not start; see #{log_path}") || 5 unless LinuxVoiceDaemon.launched?(options)

      puts LinuxVoiceDaemon.started(options)
      0
    end

    # Absolute paths: Hyprland runs it without the shell's PATH. A tap that starts it again (after a crash) starts
    # it as it was: a dry run stays one.
    def toggle_command(options = {})
      flags = [*("--dry-run" if options[:dry]), *(["--heard", options[:heard]] if options[:heard])]
      Shellwords.join([RbConfig.ruby, EXE, "voice", "toggle", *flags])
    end

    # A tap before it runs starts it first.
    def tap(word, options, run: Hyprland::RUN)
      unless running?
        return 0 if LinuxVoiceDaemon.starting? # a second tap while it loads its model

        # Esc ran this, so Esc is still bound to it, by an app that ended without letting go: let go of it now.
        HyprBind.new("escape", "", run:).release if word == "escape"
        return 0 unless word == "toggle"
        return 5 unless start(options.merge(foreground: false)).zero?
      end
      send_word(word)
    end

    def quit
      return puts("Wrangle Voice is not running") || 0 unless running?

      send_word("quit")
    end

    def send_word(word)
      UNIXSocket.open(socket_path) do |socket|
        socket.puts(word)
        socket.gets
      end
      0
    rescue SystemCallError => e
      warn "Wrangle Voice: #{e.message}"
      5
    end

    def serve(options)
      LinuxVoiceDaemon.new(options).serve
      0
    rescue Error => e
      warn "Wrangle Voice: #{e.message}"
      5
    end
  end
end
