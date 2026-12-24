# frozen_string_literal: true

require "test_helper"

# The Linux voice app as one process: started with text instead of a microphone, tapped through its socket, and
# put away. No Hyprland, panel or voxtype daemon here: each is missing, and it carries on without them.
class LinuxVoiceDaemonTest < Minitest::Test
  def with_env(values)
    saved = values.keys.to_h { [_1, ENV.fetch(_1, nil)] }
    values.each { |name, value| ENV[name] = value }
    yield
  ensure
    saved.each { |name, value| ENV[name] = value }
  end

  def test_it_answers_taps_and_puts_everything_away
    Dir.mktmpdir("wv", "/tmp") do |dir|
      fake = File.join(dir, "voxtype")
      File.write(fake, "#!/bin/sh\nexit 0\n")
      File.chmod(0o755, fake)
      with_env("XDG_RUNTIME_DIR" => dir, "XDG_STATE_HOME" => dir, "WRANGLE_VOXTYPE" => fake) do
        hyprctl = []
        front = '{"address":"0x1","class":"foot","title":"~"}'
        run = ->(*command, **) { (hyprctl << command) && (command[1] == "activewindow" ? [front, true] : ["", false]) }
        asked = Queue.new
        runner = Object.new
        runner.define_singleton_method(:call) { |args, **| (asked << args) && ['[{"action":"key","key":"ctrl+t"}]', 0] }
        runner.define_singleton_method(:stop) { nil }
        options = { key: "ctrl+alt+space", heard: "new tab", dry: true, bind: true }
        daemon = Wrangle::LinuxVoiceDaemon.new(options, run:, runner:)
        thread = Thread.new { capture_io { daemon.serve } }
        sleep 0.05 until Wrangle::LinuxVoiceCommand.running? || !thread.alive?
        assert_equal 0, Wrangle::LinuxVoiceCommand.send_word("toggle")
        assert_equal 0, Wrangle::LinuxVoiceCommand.send_word("toggle")
        assert_equal ["new tab", "--front", "--dry-run"], Timeout.timeout(5) { asked.pop }
        assert_equal 0, Wrangle::LinuxVoiceCommand.send_word("nonsense")
        assert_equal 0, Wrangle::LinuxVoiceCommand.run(%w[quit])
        _, said = thread.value
        assert_match(/bound already/, said)
        assert(hyprctl.all? { _1.first == "hyprctl" }, "only the stand-in for hyprctl was asked")
        refute File.exist?(File.join(dir, "wrangle-voice/control.sock"))
      end
    end
  end

  # A second one, started while the first loads its model, leaves at once and leaves the first's socket alone.
  def test_a_second_one_leaves_the_first_alone
    Dir.mktmpdir("wv", "/tmp") do |dir|
      with_env("XDG_RUNTIME_DIR" => dir, "XDG_STATE_HOME" => dir, "WRANGLE_VOXTYPE" => "/nowhere/voxtype") do
        first = Wrangle::LinuxVoiceDaemon.lock(Wrangle::LinuxVoiceDaemon.made_dir)
        socket = File.join(dir, "wrangle-voice/control.sock")
        File.write(socket, "")
        run = ->(*) { flunk "the second one asked Hyprland" }
        assert_output(nil, /already running/) { Wrangle::LinuxVoiceDaemon.new({ key: "x" }, run:).serve }
        assert File.exist?(socket)
      ensure
        first&.close
      end
    end
  end

  def test_without_voxtype_it_says_how_to_set_it_up
    Dir.mktmpdir("wv", "/tmp") do |dir|
      with_env("XDG_RUNTIME_DIR" => dir, "WRANGLE_VOXTYPE" => "/nowhere/voxtype") do
        assert_output(nil, /voxtype setup model/) do
          assert_equal 5, Wrangle::LinuxVoiceCommand.run(%w[--foreground])
        end
      end
    end
  end
end
