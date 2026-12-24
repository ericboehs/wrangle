# frozen_string_literal: true

require "fileutils"
require "open3"
require "timeout"

module Wrangle
  # Speech for Wrangle Voice on Linux: a voxtype daemon of wrangle's own, with Parakeet Ultra. It has its own
  # config and its own runtime directory, so it never touches the user's voxtype or Omarchy's, and both can run at
  # once. No hotkey, tray, notifications, OSD or history: wrangle starts and stops each recording, and the words go
  # to a file only it reads.
  class Voxtype
    MODEL = "parakeet-ultra-Q8_0.gguf"
    SETUP = "install voxtype 1.3 or later (https://voxtype.io), then run: voxtype setup model " \
            "(choose Parakeet Ultra Q8_0), or set WRANGLE_VOXTYPE to its binary"
    WORKER_SETUP = "reinstall voxtype, or set VOXTYPE_GGUF_WORKER to it"
    # Where a system package puts the worker.
    SYSTEM = %w[/usr/lib/voxtype /usr/local/lib/voxtype].freeze
    # The daemon loads the model at start; a recording is transcribed in about a second.
    READY = 60
    HEARD = 30

    # The binary: WRANGLE_VOXTYPE, else voxtype on PATH, else a user-local install under ~/.local/opt.
    def self.binary(env: ENV, home: Dir.home)
      chosen = env["WRANGLE_VOXTYPE"].to_s
      return (File.executable?(chosen) ? chosen : nil) unless chosen.empty?

      on_path = env["PATH"].to_s.split(File::PATH_SEPARATOR).map { File.join(_1, "voxtype") }
      local = Dir.glob(File.join(home, ".local/opt/voxtype-*/bin/voxtype")).max_by { Gem::Version.new(version(_1)) }
      [*on_path, local].compact.find { File.file?(_1) && File.executable?(_1) }
    end

    def self.version(path) = path[%r{voxtype-(\d+(?:\.\d+)*)/bin}, 1] || "0"

    def self.models(env: ENV, home: Dir.home)
      data = env["XDG_DATA_HOME"].to_s.empty? ? File.join(home, ".local/share") : env["XDG_DATA_HOME"]
      File.join(data, "voxtype/models")
    end

    # For `wrangle doctor`: [state, note].
    def self.check(env: ENV, home: Dir.home)
      found = binary(env:, home:)
      return ["off", SETUP] unless found

      model = File.join(models(env:, home:), MODEL)
      return ["off", "#{found} has no #{MODEL}; run: #{found} setup model"] unless File.file?(model)

      return ["off", "#{found} needs voxtype-gguf-worker, which is not there; #{WORKER_SETUP}"] unless
        worker(found, env:)

      ["ok", "#{found} with Parakeet Ultra"]
    end

    # The program voxtype runs a GGUF model in. voxtype looks for that name beside itself and on PATH; the files of
    # a release download keep the release's name, voxtype-VERSION-SYSTEM.gguf-worker, which it does not find.
    def self.worker(binary, env: ENV, system: SYSTEM)
      chosen = env["VOXTYPE_GGUF_WORKER"].to_s
      return (File.executable?(chosen) ? chosen : nil) unless chosen.empty?

      # Its own first, then the system's, so another voxtype's worker on PATH is not taken instead.
      own = [binary, File.realpath(binary)].flat_map do |path|
        [File.join(File.dirname(path), "voxtype-gguf-worker"), "#{path}.gguf-worker"]
      end
      folders = [*system, *env["PATH"].to_s.split(File::PATH_SEPARATOR)]
      [*own, *folders.map { File.join(_1, "voxtype-gguf-worker") }].find { File.file?(_1) && File.executable?(_1) }
    end

    attr_reader :dir

    def initialize(binary:, dir:, env: ENV, sleeper: Kernel.method(:sleep), clock: lambda {
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    })
      @binary = binary
      @dir = dir
      @env = env
      @sleeper = sleeper
      @clock = clock
      @pid = nil
      @take = 0
    end

    def config_path = File.join(dir, "voxtype.toml")
    def state_path = File.join(dir, "state")
    # Each recording's words go to a file of its own: voxtype takes the file of a start it ignores, as it does
    # while it transcribes, for the transcript it is working on.
    def heard_path = File.join(dir, "heard-#{@take}.txt")
    def runtime = File.join(dir, "run")
    # The daemon's microphone level, 16-byte records; the panel reads it.
    def levels = File.join(runtime, "voxtype/audio.sock")

    def config
      <<~TOML
        # Wrangle Voice's own voxtype; written by wrangle at every start. Your own voxtype config is not used.
        engine = "parakeet"
        state_file = #{quoted(state_path)}

        [hotkey]
        enabled = false

        [audio]
        device = "default"
        max_duration_secs = 60

        [audio.feedback]
        enabled = false

        [output]
        mode = "file"
        file_path = #{quoted(File.join(dir, "heard.txt"))}
        file_mode = "overwrite"
        fallback_to_clipboard = false
        keep_undelivered_text = false

        [output.notification]
        on_recording_start = false
        on_recording_stop = false
        on_transcription = false
        on_no_speech = false

        [osd]
        enabled = false

        [history]
        enabled = false

        [tray]
        enabled = false

        [omarchy]
        link_settings_plugin = false

        [meeting]
        enabled = false

        [parakeet]
        model = #{quoted(MODEL)}
      TOML
    end

    # Starts the daemon and waits until the model is loaded.
    def start(log: File::NULL)
      reap
      FileUtils.mkdir_p(runtime, mode: 0o700)
      File.chmod(0o700, dir, runtime)
      File.write(config_path, config)
      FileUtils.rm_f([state_path, *transcripts])
      # Quiet: errors only, so no transcript reaches the log whatever RUST_LOG says. Appended, as the app's own.
      @pid = Process.spawn(daemon_env.merge("RUST_LOG" => nil), @binary, "-c", config_path, "--tray=false",
                           "--omarchy-link-settings-plugin=false", "-q", "daemon",
                           in: File::NULL, out: [log, "a"], err: [log, "a"], pgroup: true)
      wait_for(READY, "voxtype did not load its model; see #{log}") do
        raise DriverUnavailable, "voxtype stopped; see #{log}" if gone?

        state == "idle"
      end
    end

    # Ends the daemon. What was heard last is not kept.
    def stop
      FileUtils.rm_f(transcripts)
      return unless @pid

      Process.kill("TERM", @pid)
      Timeout.timeout(5) { Process.wait(@pid) }
    rescue Timeout::Error
      Process.kill("KILL", @pid)
      Process.wait(@pid)
    rescue SystemCallError
      nil
    ensure
      @pid = nil
    end

    def gone?
      return true unless @pid

      Process.wait(@pid, Process::WNOHANG) ? true : false
    rescue SystemCallError
      true
    end

    def state
      File.read(state_path).strip
    rescue SystemCallError
      ""
    end

    # A transcription still going (of a recording that was cancelled meanwhile) is cancelled first: voxtype would
    # ignore the start and write that one's words where this one's go.
    def record
      settle
      FileUtils.rm_f(transcripts)
      @take += 1
      command("start", "--file=#{heard_path}", "--no-osd")
    end

    def cancel = command("cancel")

    # Stops the recording and returns what was heard, "" for nothing.
    def heard
      # This recording's own: a new one may start while this still waits, and its file is not this one's to
      # read or delete.
      take = @take
      path = heard_path
      command("stop")
      idle_since = nil
      wait_for(HEARD, "voxtype did not finish in #{HEARD} s") do
        next true if @take != take || (File.file?(path) && state == "idle")

        # Idle and nothing written for a moment: there was no speech.
        idle_since = state == "idle" ? idle_since || @clock.call : nil
        idle_since && @clock.call - idle_since > 1
      end
      @take == take && File.file?(path) ? File.read(path, encoding: Encoding::UTF_8).scrub.strip : ""
    ensure
      FileUtils.rm_f([path, "#{path}.done"]) # read once, not kept
    end

    private

    def transcripts = Dir.glob(File.join(dir, "heard*.txt{,.done}"))

    def settle
      return if ["idle", ""].include?(state)

      command("cancel")
      wait_for(5, "voxtype did not stop transcribing") { state == "idle" }
    end

    # A daemon of this app's that outlived it (killed, so it could not stop it) holds the lock: it goes first. Only
    # one started with this config, as its command line shows.
    def reap
      pid = Integer(File.read(File.join(runtime, "voxtype/pid")).strip, 10)
      return unless File.binread("/proc/#{pid}/cmdline").split("\0").include?(config_path)

      Process.kill("TERM", pid)
      wait_for(5, "an old voxtype of Wrangle Voice did not stop (pid #{pid})") { !alive?(pid) }
    rescue SystemCallError, ArgumentError
      nil
    end

    # Not a zombie either: one this process started stays one until it is waited for.
    def alive?(pid)
      File.read("/proc/#{pid}/stat")[/\) (\w)/, 1] != "Z"
    rescue SystemCallError
      false
    end

    def quoted(text) = %("#{text.gsub("\\", "\\\\\\\\").gsub('"', '\\"')}")

    # Its runtime directory is its own: voxtype keeps its lock and sockets in $XDG_RUNTIME_DIR/voxtype, which the
    # user's voxtype uses. PipeWire and PulseAudio are still found in the real one.
    def daemon_env
      real = @env["XDG_RUNTIME_DIR"].to_s
      env = { "XDG_RUNTIME_DIR" => runtime, "VOXTYPE_GGUF_WORKER" => Voxtype.worker(@binary, env: @env) }.compact
      return env if real.empty?

      env.merge("PIPEWIRE_RUNTIME_DIR" => @env["PIPEWIRE_RUNTIME_DIR"] || real,
                "PULSE_RUNTIME_PATH" => @env["PULSE_RUNTIME_PATH"] || File.join(real, "pulse"))
    end

    def command(*words)
      output, status = Open3.capture2e(daemon_env, @binary, "-c", config_path, "record", *words)
      raise DriverUnavailable, "voxtype record #{words.first} failed: #{output.strip[0, 200]}" unless status.success?
    rescue SystemCallError => e
      raise DriverUnavailable, "voxtype: #{e.message}"
    end

    def wait_for(seconds, message)
      deadline = @clock.call + seconds
      until yield
        raise DriverUnavailable, message if @clock.call > deadline

        @sleeper.call(0.05)
      end
    end
  end
end
