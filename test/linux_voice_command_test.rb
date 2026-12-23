# frozen_string_literal: true

require "test_helper"

# `wrangle voice` on Linux: the client side, with the daemon's socket played by a test server.
class LinuxVoiceCommandTest < Minitest::Test
  Command = Wrangle::LinuxVoiceCommand

  def test_its_directory_is_in_the_runtime_dir
    assert_equal "/run/user/7/wrangle-voice", Command.dir({ "XDG_RUNTIME_DIR" => "/run/user/7" })
    assert_equal File.join(Dir.tmpdir, "wrangle-voice"), Command.dir({})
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

  private

  def with_socket(path)
    Command.instance_variable_set(:@socket_path, path)
    yield
  ensure
    Command.instance_variable_set(:@socket_path, nil)
  end
end
