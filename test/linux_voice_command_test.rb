# frozen_string_literal: true

require "test_helper"

# `wrangle voice` on Linux: the client side, with the daemon's socket played by a test server.
class LinuxVoiceCommandTest < Minitest::Test
  Command = Wrangle::LinuxVoiceCommand

  def test_its_directory_is_in_the_runtime_dir
    assert_equal "/run/user/7/wrangle-voice", Command.dir({ "XDG_RUNTIME_DIR" => "/run/user/7" })
    # Not in a shared /tmp, where anyone could make it first.
    assert_raises(Wrangle::DriverUnavailable) { Command.dir({}) }
  end

  def test_its_directory_must_be_its_own
    Dir.mktmpdir("wv", "/tmp") do |base|
      with_env("XDG_RUNTIME_DIR" => base) do
        assert_equal File.join(base, "wrangle-voice"), Wrangle::LinuxVoiceDaemon.made_dir
        File.chmod(0o755, File.join(base, "wrangle-voice"))
        assert_raises(Wrangle::DriverUnavailable) { Wrangle::LinuxVoiceDaemon.made_dir }
        FileUtils.rm_rf(File.join(base, "wrangle-voice"))
        File.symlink(Dir.mktmpdir("other", "/tmp"), File.join(base, "wrangle-voice"))
        assert_raises(Wrangle::DriverUnavailable) { Wrangle::LinuxVoiceDaemon.made_dir }
      end
    end
  end

  # Two quick taps while it loads its model: the second sees it starting and starts no other.
  def test_a_tap_while_it_starts_starts_no_second_one
    Dir.mktmpdir("wv", "/tmp") do |base|
      with_env("XDG_RUNTIME_DIR" => base) do
        held = Wrangle::LinuxVoiceDaemon.lock(Wrangle::LinuxVoiceDaemon.made_dir)
        launched = []
        daemon = Wrangle::LinuxVoiceDaemon.singleton_class
        daemon.alias_method(:real_launched?, :launched?)
        daemon.define_method(:launched?) { |options, **| (launched << options) && false }
        assert Wrangle::LinuxVoiceDaemon.starting?
        assert_equal 0, Command.tap("toggle", { key: "ctrl+alt+space" })
        assert_output(/already running/) { assert_equal 0, Command.run(%w[start]) }
        assert_empty launched
        held.close
        refute Wrangle::LinuxVoiceDaemon.starting?
      ensure
        daemon.alias_method(:launched?, :real_launched?)
      end
    end
  end

  def test_a_tap_that_starts_it_again_keeps_a_dry_run
    command = Command.toggle_command({ dry: true, heard: "new tab" })
    assert command.end_with?("voice toggle --dry-run --heard new\\ tab"), command
    assert_equal Command.toggle_command, Command.toggle_command({ key: "ctrl+alt+j", bind: true })
  end

  def test_usage
    assert_output(nil, /usage: wrangle voice/) { assert_equal 2, Command.run(%w[sing]) }
    assert_output(nil, /usage: wrangle voice/) { assert_equal 2, Command.run(%w[toggle extra]) }
    assert_output(nil, /invalid option/) { assert_equal 2, Command.run(%w[--loud]) }
  end

  def test_what_it_says_once_started
    text = Wrangle::LinuxVoiceDaemon.started({ key: "ctrl+alt+space", bind: true })
    assert_match(/ctrl\+alt\+space is bound until you quit it/, text)
    assert_includes text, Wrangle::HyprBind.line("ctrl+alt+space", Command.toggle_command,
                                                 lua: File.exist?(File.expand_path("~/.config/hypr/hyprland.lua")))
    assert_includes Command.toggle_command, "#{Command::EXE} voice toggle"
    refute_match(/bound until/, Wrangle::LinuxVoiceDaemon.started({ key: "ctrl+alt+space" }))
  end

  def test_taps_go_to_the_running_app
    Dir.mktmpdir("wv", "/tmp") do |dir|
      path = File.join(dir, "c.sock")
      server = UNIXServer.new(path)
      heard = Queue.new
      thread = Thread.new do
        loop do
          client = server.accept
          word = client.gets
          heard << word.strip if word
          client.puts("ok") if word
          client.close
        end
      end
      with_socket(path) do
        assert Command.running?
        assert_equal 0, Command.run(%w[toggle])
        assert_output("Wrangle Voice is already running. Stop it with: wrangle voice quit\n") do
          assert_equal 0, Command.run(%w[start])
        end
      end
      assert_equal "toggle", heard.pop
    ensure
      thread&.kill
      server&.close
    end
  end

  def test_nothing_running
    with_socket("/nowhere/c.sock") do
      refute Command.running?
      calls = []
      run = ->(*command, **) { (calls << command) && ["ok", true] }
      assert_equal 0, Command.tap("escape", {}, run:), "esc with nothing running only lets go of esc"
      assert_equal [["hyprctl", "eval", 'hl.unbind("ESCAPE")']], calls
      assert_equal 0, Command.tap("stop", {}, run:)
      assert_equal 1, calls.length
      assert_output("Wrangle Voice is not running\n") { assert_equal 0, Command.run(%w[quit]) }
      assert_output("Wrangle Voice is not running\n") { assert_equal 1, Command.run(%w[status]) }
    end
  end

  def test_the_runner_names_the_app_not_a_terminal
    Dir.mktmpdir do |dir|
      exe = File.join(dir, "wrangle")
      File.write(exe, 'puts ARGV.join(" "); puts ENV["WRANGLE_VOICE_EXPECTED_BATCH"].to_s; ' \
                      'warn "allow this terminal"; exit(ARGV.include?("--fail") ? 1 : 0)')
      runner = Wrangle::LinuxVoiceRunner.new(exe:)
      output, status = runner.call(["new tab", "--front"], expected: "[]")
      assert_equal 0, status
      assert_equal ["[]", "allow this terminal", "do new tab --front"], output.split("\n").sort
      output, status = runner.call(["--fail"])
      assert_equal 1, status
      assert_match(/allow Wrangle Voice/, output)
      assert_nil runner.stop
    end
  end

  def runner_script(dir, body)
    exe = File.join(dir, "wrangle")
    File.write(exe, body)
    exe
  end

  # A stop that came before the run had a process is kept: the run does not start.
  def test_the_runner_starts_nothing_once_stopped
    Dir.mktmpdir do |dir|
      exe = runner_script(dir, "File.write(#{File.join(dir, "ran").inspect}, 'yes')")
      runner = Wrangle::LinuxVoiceRunner.new(exe:)
      assert_equal Wrangle::LinuxVoiceRunner::STOPPED, runner.call(["new tab"], live: -> { false })
      refute File.exist?(File.join(dir, "ran"))
    end
  end

  # KILL follows TERM only for a run that is still going: never at a pid that ended, perhaps someone else's now.
  def test_the_runner_kills_only_what_is_still_running
    Dir.mktmpdir do |dir|
      exe = runner_script(dir, "trap('TERM') { exit 0 }; puts 'up'; $stdout.flush; sleep 5")
      sent = []
      kill = ->(signal, pid) { (sent << signal) && Process.kill(signal, pid) }
      runner = Wrangle::LinuxVoiceRunner.new(exe:, grace: 0.3, kill:)
      thread = Thread.new { runner.call([]) }
      sleep 0.05 until runner.instance_variable_get(:@pid)
      sleep 0.3 # its TERM trap is set
      runner.stop
      assert_equal 0, thread.value.last
      sleep 0.5
      assert_equal ["TERM"], sent
    end
  end

  private

  def with_env(values)
    saved = values.keys.to_h { [_1, ENV.fetch(_1, nil)] }
    values.each { |name, value| ENV[name] = value }
    yield
  ensure
    saved.each { |name, value| ENV[name] = value }
  end

  def with_socket(path)
    Command.instance_variable_set(:@socket_path, path)
    yield
  ensure
    Command.instance_variable_set(:@socket_path, nil)
  end
end
