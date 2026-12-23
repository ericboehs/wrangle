# frozen_string_literal: true

require "test_helper"

# Wrangle Voice's own voxtype daemon, with a shell script in voxtype's place.
class VoxtypeTest < Minitest::Test
  FAKE = <<~SH
    #!/bin/sh
    config=$2
    shift 2
    state=$(sed -n 's/^state_file = "\\(.*\\)"/\\1/p' "$config")
    heard=$(sed -n 's/^file_path = "\\(.*\\)"/\\1/p' "$config")
    case "$*" in
      *daemon)
        echo "$XDG_RUNTIME_DIR $PIPEWIRE_RUNTIME_DIR" > "$state.env"; echo idle > "$state"
        mkdir -p "$XDG_RUNTIME_DIR/voxtype"; echo $$ > "$XDG_RUNTIME_DIR/voxtype/pid"
        trap 'kill $!; exit 0' TERM; sleep 30 & wait ;;
      "record start"*) echo recording > "$state"; echo "$*" >> "$state.log" ;;
      "record stop") echo idle > "$state"; if [ -f "$state.say" ]; then mv "$state.say" "$heard"; fi ;;
      "record cancel") echo idle > "$state" ;;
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
      assert_equal "ok", Wrangle::Voxtype.check(env:, home: dir).first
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
      assert_match(/start --file=.*heard.txt --no-osd/, File.read(File.join(dir, "voice/state.log")))
      File.write(File.join(dir, "voice/state.say"), "Open Ghosty.\n")
      assert_equal "Open Ghosty.", ears.heard
      ears.record
      assert_equal "", ears.heard, "idle with nothing written is silence"
      ears.cancel
      refute ears.gone?
      ears.stop
      assert ears.gone?
      refute File.exist?(File.join(dir, "voice/heard.txt")), "what was heard is not kept"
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
