# frozen_string_literal: true

require "test_helper"

# Wrangle Voice's own voxtype daemon, with a shell script in voxtype's place.
class VoxtypeTest < Minitest::Test
  FAKE = <<~SH
    #!/bin/sh
    config=$2
    shift 2
    state=$(sed -n 's/^state_file = "\\(.*\\)"/\\1/p' "$config")
    now=$(cat "$state" 2>/dev/null)
    case "$*" in
      *daemon)
        echo "$XDG_RUNTIME_DIR $PIPEWIRE_RUNTIME_DIR" > "$state.env"; echo idle > "$state"
        mkdir -p "$XDG_RUNTIME_DIR/voxtype"; echo $$ > "$XDG_RUNTIME_DIR/voxtype/pid"
        trap 'kill $!; exit 0' TERM; sleep 30 & wait ;;
      # As voxtype does: a start while it transcribes is ignored, but the words go to the file it names.
      "record start"*)
        echo "${3#--file=}" > "$state.file"; echo "$*" >> "$state.log"
        if [ "$now" = transcribing ]; then mv "$state.late" "$(cat "$state.file")"; echo idle > "$state"
        else echo recording > "$state"; fi ;;
      "record stop")
        [ "$now" = recording ] || exit 0
        echo idle > "$state"; if [ -f "$state.say" ]; then mv "$state.say" "$(cat "$state.file")"; fi ;;
      "record cancel") echo idle > "$state"; rm -f "$state.late" ;;
    esac
  SH

  def with_fake
    Dir.mktmpdir do |dir|
      binary = File.join(dir, "bin/voxtype")
      FileUtils.mkdir_p(File.dirname(binary))
      File.write(binary, FAKE)
      File.chmod(0o755, binary)
      yield binary, dir
    end
  end

  def test_found_by_env_then_path_then_a_local_install
    with_fake do |binary, dir|
      assert_equal binary, Wrangle::Voxtype.binary(env: { "WRANGLE_VOXTYPE" => binary }, home: dir)
      assert_nil Wrangle::Voxtype.binary(env: { "WRANGLE_VOXTYPE" => "/nowhere/voxtype" }, home: dir)
      assert_equal binary, Wrangle::Voxtype.binary(env: { "PATH" => File.dirname(binary) }, home: dir)
      %w[1.2.0 1.3.2 1.10.0].each do |version|
        local = File.join(dir, ".local/opt/voxtype-#{version}/bin/voxtype")
        FileUtils.mkdir_p(File.dirname(local))
        FileUtils.cp(binary, local)
      end
      assert_equal File.join(dir, ".local/opt/voxtype-1.10.0/bin/voxtype"),
                   Wrangle::Voxtype.binary(env: { "PATH" => "/nowhere" }, home: dir)
    end
  end

  def test_doctor_says_what_is_missing
    with_fake do |binary, dir|
      state, note = Wrangle::Voxtype.check(env: { "PATH" => "/nowhere" }, home: dir)
      assert_equal "off", state
      assert_match(/voxtype setup model/, note)

      env = { "WRANGLE_VOXTYPE" => binary, "XDG_DATA_HOME" => File.join(dir, "data") }
      assert_match(/no parakeet-ultra-Q8_0.gguf/, Wrangle::Voxtype.check(env:, home: dir).last)
      FileUtils.mkdir_p(File.join(dir, "data/voxtype/models"))
      FileUtils.touch(File.join(dir, "data/voxtype/models/parakeet-ultra-Q8_0.gguf"))
      env["PATH"] = "/nowhere"
      state, note = Wrangle::Voxtype.check(env:, home: dir)
      assert_equal "off", state
      assert_match(/needs voxtype-gguf-worker, which is not there; .*VOXTYPE_GGUF_WORKER/, note)
      program(dir, "bin/voxtype-gguf-worker")
      assert_equal "ok", Wrangle::Voxtype.check(env:, home: dir).first
    end
  end

  def program(dir, name)
    File.join(dir, name).tap do |path|
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "#!/bin/sh\n")
      File.chmod(0o755, path)
    end
  end

  # A release download keeps its long names, and voxtype does not look for its worker under that one.
  def test_the_worker_of_a_release_download_is_found_and_named_to_voxtype
    with_fake do |binary, dir|
      env = { "PATH" => "/nowhere" }
      assert_nil Wrangle::Voxtype.worker(binary, env:)
      worker = program(dir, "bin/voxtype.gguf-worker")
      assert_equal worker, Wrangle::Voxtype.worker(binary, env:)
      told = Wrangle::Voxtype.new(binary:, dir:, env:).send(:daemon_env)
      assert_equal worker, told["VOXTYPE_GGUF_WORKER"]

      mine = program(dir, "mine")
      assert_equal mine, Wrangle::Voxtype.worker(binary, env: { "VOXTYPE_GGUF_WORKER" => mine })
      assert_nil Wrangle::Voxtype.worker(binary, env: { "VOXTYPE_GGUF_WORKER" => "/nowhere" })
      on_path = program(dir, "elsewhere/voxtype-gguf-worker")
      path = { "PATH" => File.dirname(on_path) }
      assert_equal worker, Wrangle::Voxtype.worker(binary, env: path), "its own before another voxtype's"
      File.delete(worker)
      system = program(dir, "system/voxtype-gguf-worker")
      assert_equal system, Wrangle::Voxtype.worker(binary, env: path, system: [File.dirname(system)]),
                   "the system's before one on PATH"
      assert_equal on_path, Wrangle::Voxtype.worker(binary, env: path)
    end
  end

  def test_its_config_turns_off_everything_but_the_file
    config = Wrangle::Voxtype.new(binary: "voxtype", dir: '/run/a "b"').config
    %w[hotkey osd history tray audio.feedback].each do |part|
      assert_match(/\[#{Regexp.escape(part)}\]\nenabled = false/, config)
    end
    assert_match(/link_settings_plugin = false/, config)
    assert_match(/mode = "file"/, config)
    assert_match(%r{file_path = "/run/a \\"b\\"/heard.txt"}, config)
    assert_match(/on_transcription = false/, config)
    assert_match(/max_duration_secs = 60/, config)
  end

  def test_a_recording_from_start_to_words
    with_fake do |binary, dir|
      ears = Wrangle::Voxtype.new(binary:, dir: File.join(dir, "voice"), env: { "XDG_RUNTIME_DIR" => "/run/user/7" })
      ears.start
      assert_equal "#{dir}/voice/run /run/user/7", File.read(File.join(dir, "voice/state.env")).strip
      assert_equal "40700", format("%o", File.stat(File.join(dir, "voice/run")).mode)
      ears.record
      assert_equal "recording", ears.state
      assert_match(/start --file=.*heard-1.txt --no-osd/, File.read(File.join(dir, "voice/state.log")))
      File.write(File.join(dir, "voice/state.say"), "Open Ghosty.\n")
      assert_equal "Open Ghosty.", ears.heard
      ears.record
      assert_equal "", ears.heard, "idle with nothing written is silence"
      ears.cancel
      refute ears.gone?
      ears.stop
      assert ears.gone?
      assert_empty Dir.glob(File.join(dir, "voice/heard*")), "what was heard is not kept"
    ensure
      ears&.stop
    end
  end

  def test_words_are_deleted_once_read
    with_fake do |binary, dir|
      ears = Wrangle::Voxtype.new(binary:, dir: File.join(dir, "voice"))
      ears.start
      ears.record
      File.write(File.join(dir, "voice/state.say"), "New tab.\n")
      assert_equal "New tab.", ears.heard
      assert_empty Dir.glob(File.join(dir, "voice/heard*"))
    ensure
      ears&.stop
    end
  end

  # A request stopped while it was transcribed, then a new one at once: the late words of the first are not
  # taken for the second's.
  def test_a_transcription_still_going_is_cancelled_before_the_next_recording
    with_fake do |binary, dir|
      ears = Wrangle::Voxtype.new(binary:, dir: File.join(dir, "voice"))
      ears.start
      ears.record
      File.write(File.join(dir, "voice/state"), "transcribing\n")
      File.write(File.join(dir, "voice/state.late"), "Click delete.\n")
      ears.record
      File.write(File.join(dir, "voice/state.say"), "New tab.\n")
      assert_equal "New tab.", ears.heard
    ensure
      ears&.stop
    end
  end

  # A tap again while the last words are still waited for: the old wait gives up and leaves the new file alone.
  def test_an_older_wait_leaves_a_newer_recording_alone
    with_fake do |binary, dir|
      voice = File.join(dir, "voice")
      newer = nil
      clock = lambda do
        newer&.call
        newer = nil
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end
      ears = Wrangle::Voxtype.new(binary:, dir: voice, clock:)
      ears.start
      ears.record
      File.write(File.join(voice, "state.say"), "")
      newer = lambda do
        ears.record
        File.write(File.join(voice, "heard-2.txt"), "New tab.\n")
      end
      assert_equal "", ears.heard
      assert_path_exists File.join(voice, "heard-2.txt")
    ensure
      ears&.stop
    end
  end

  def test_it_logs_quietly_and_appends
    with_fake do |binary, dir|
      log = File.join(dir, "voice.log")
      File.write(log, "before\n")
      File.write(binary, File.read(binary).sub("case", "echo \"args $* RUST_LOG=${RUST_LOG-unset}\"\ncase"))
      ears = Wrangle::Voxtype.new(binary:, dir: File.join(dir, "voice"), env: { "RUST_LOG" => "debug" })
      ears.start(log:)
      text = File.read(log)
      assert text.start_with?("before\n"), "the app's log is kept"
      assert_match(/args .* -q daemon RUST_LOG=unset/, text)
    ensure
      ears&.stop
    end
  end

  def test_a_daemon_left_by_a_killed_app_goes_first
    skip "reads /proc" unless File.directory?("/proc/self")

    with_fake do |binary, dir|
      old = Wrangle::Voxtype.new(binary:, dir: File.join(dir, "voice"))
      old.start
      Wrangle::Voxtype.new(binary:, dir: File.join(dir, "voice")).tap(&:start).stop
      sleep 0.2
      assert old.gone?
    ensure
      old&.stop
    end
  end

  def test_a_daemon_that_never_gets_ready
    with_fake do |binary, dir|
      File.write(binary, "#!/bin/sh\nexit 1\n")
      now = 0
      ears = Wrangle::Voxtype.new(binary:, dir: File.join(dir, "v"), sleeper: ->(_) { now += 1 }, clock: -> { now })
      assert_raises(Wrangle::DriverUnavailable) { ears.start }
      assert_raises(Wrangle::DriverUnavailable) { ears.record }
    end
  end
end
