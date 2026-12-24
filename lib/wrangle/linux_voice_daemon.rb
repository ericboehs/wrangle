# frozen_string_literal: true

require "fileutils"
require "shellwords"
require "socket"

module Wrangle
  # The running app: its voxtype, its panel, its keys and its socket, all put away when it ends.
  class LinuxVoiceDaemon
    # In the background, logging to the log; true once it answers.
    def self.launched?(options, seconds: 90)
      log = LinuxVoiceCommand.log_path
      FileUtils.mkdir_p(File.dirname(log))
      args = [RbConfig.ruby, LinuxVoiceCommand::EXE, "voice", "__serve", "--key", options[:key]]
      args << "--bind" if options[:bind]
      args << "--dry-run" if options[:dry]
      args.push("--heard", options[:heard]) if options[:heard]
      Process.detach(Process.spawn(*args, in: File::NULL, out: [log, "a"], err: [log, "a"], pgroup: true))
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
      sleep 0.1 until LinuxVoiceCommand.running? || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      LinuxVoiceCommand.running?
    end

    # Its directory, made if need be, and refused unless it is a real directory of this user's alone.
    def self.made_dir
      path = LinuxVoiceCommand.dir
      FileUtils.mkdir_p(path, mode: 0o700)
      stat = File.lstat(path)
      unless stat.directory? && stat.uid == Process.uid && (stat.mode & 0o777) == 0o700
        raise DriverUnavailable, "#{path} must be a directory of yours alone (mode 700)"
      end

      path
    end

    # The one app: whoever holds the lock in its directory, from before its model loads until it ends. nil when
    # another has it.
    def self.lock(path = File.dirname(LinuxVoiceCommand.socket_path))
      # Open for as long as it runs: the lock is the open file.
      file = File.open( # rubocop:disable Style/FileOpen
        File.join(path, "lock"), File::RDWR | File::CREAT, 0o600
      )
      return file if file.flock(File::LOCK_EX | File::LOCK_NB)

      file.close
      nil
    end

    # Started, but not answering yet: loading its model.
    def self.starting?
      file = lock or return true
      file.close
      false
    rescue SystemCallError
      false
    end

    # What `wrangle voice` says once it runs: the line that keeps the key.
    def self.started(options)
      lua = File.exist?(File.expand_path("~/.config/hypr/hyprland.lua"))
      file = lua ? "~/.config/hypr/bindings.lua" : "~/.config/hypr/hyprland.conf"
      bound = options[:bind] ? "#{options[:key]} is bound until you quit it or Hyprland restarts.\n" : ""
      <<~TEXT
        Wrangle Voice is running. #{bound}To keep the key, add this line to #{file}:
          #{HyprBind.line(options[:key], LinuxVoiceCommand.toggle_command(options), lua:)}
        Tap #{options[:key]} to talk, tap again to send; esc cancels. End it with: wrangle voice quit
      TEXT
    end

    # run: how hyprctl is run, for its keys and windows; runner: what runs `wrangle do`.
    def initialize(options, run: Hyprland::RUN, runner: LinuxVoiceRunner.new)
      @options = options
      @run = run
      @runner = runner
      @dir = LinuxVoiceCommand.dir
    end

    # Only one at a time: a second one, as two quick taps start while the first loads its model, leaves at once
    # and touches nothing of the first's.
    def serve
      @lock = self.class.lock(self.class.made_dir)
      return warn("Wrangle Voice is already running") unless @lock

      log = LinuxVoiceCommand.log_path
      @ears = hearing(log)
      @hud = VoiceHud.new(levels: @ears.levels, log:)
      warn @hud.problem unless @hud.start
      bind_key
      @escape = HyprBind.new("escape", command("escape"), run: @run)
      @escape.reclaim # Esc bound by one that was killed would be swallowed in every app until it is let go of
      settings = @options.slice(:dry, :heard).merge(chord: @options[:key])
      @voice = LinuxVoice.new(hud: @hud, ears: @ears, escape: @escape, desktop: Hyprland.new(run: @run),
                              runner: @runner, settings:)
      listen
      %w[TERM INT].each { |signal| trap(signal) { Thread.new { @voice.post(:quit) } } }
      @voice.run
    ensure
      close
    end

    private

    def hearing(log)
      binary = Voxtype.binary or raise DriverUnavailable, Voxtype::SETUP
      Voxtype.new(binary:, dir: @dir).tap { _1.start(log:) unless @options[:heard] }
    end

    # Only with --bind, and never over someone else's key.
    def bind_key
      return unless @options[:bind]

      @key = HyprBind.new(@options[:key], LinuxVoiceCommand.toggle_command(@options), run: @run)
      warn "#{@options[:key]} is bound already; not binding it" unless @key.bind
    end

    def command(word) = Shellwords.join([RbConfig.ruby, LinuxVoiceCommand::EXE, "voice", word])

    def listen
      path = File.join(@dir, "control.sock")
      FileUtils.rm_f(path)
      @server = UNIXServer.new(path)
      File.chmod(0o600, path)
      Thread.new do
        loop { answer(@server.accept) }
      rescue IOError, SystemCallError
        nil # closed as it ends
      end
    end

    # A probe connects and hangs up without a word.
    def answer(client)
      word = client.gets.to_s.strip
      return if word.empty?

      @voice.post(word == "quit" ? :quit : word.to_sym) if [*LinuxVoiceCommand::TAPS, "quit"].include?(word)
      client.puts("ok")
    rescue IOError, SystemCallError
      nil
    ensure
      client.close
    end

    def close
      return unless @lock

      @escape&.unbind
      @key&.unbind
      @server&.close
      FileUtils.rm_f(File.join(@dir, "control.sock"))
      @hud&.close
      @ears&.stop
      @lock.close
    end
  end
end
