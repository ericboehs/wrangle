# frozen_string_literal: true

require "test_helper"
require "tmpdir"

# The kept-running helper must behave like the one-shot helper from the outside: one answer per
# request, the same deadline, and no way for a hung or dead helper to wedge the session.
class MacOSHelperServerTest < Minitest::Test
  FAKE = <<~RUBY
    #!/usr/bin/env ruby
    require "json"
    abort "expected --serve" unless ARGV == ["--serve"]
    STDOUT.sync = true
    STDIN.each_line do |line|
      request = JSON.parse(line)
      case request["op"]
      when "hang" then sleep 30
      when "die" then exit 3
      when "env" then puts JSON.generate("version" => "1.2", "ok" => true, "value" => { "keys" => ENV.keys.sort })
      else puts JSON.generate("version" => "1.2", "ok" => true, "value" => { "pid" => Process.pid, "op" => request["op"] })
      end
    end
  RUBY

  def setup
    @dir = Dir.mktmpdir
    @fake = File.join(@dir, "served-helper")
    File.write(@fake, FAKE)
    File.chmod(0o755, @fake)
  end

  def teardown
    @helper&.close
    FileUtils.remove_entry(@dir)
  end

  def helper(timeout: 5, environment: { "PATH" => ENV.fetch("PATH", nil), "HOME" => Dir.home })
    runner = Wrangle::MacOSHelper::ServerRunner.new(command: [RbConfig.ruby, @fake], environment:, timeout:)
    @helper = Wrangle::MacOSHelper.new(runner:)
  end

  def test_one_process_answers_every_request
    served = helper
    first = served.request("ping")
    second = served.request("ping")
    assert_equal first["pid"], second["pid"]
  end

  def test_a_hung_request_times_out_and_the_next_request_gets_a_fresh_helper
    served = helper(timeout: 1)
    before = served.request("ping")["pid"]
    assert_raises(Wrangle::DriverTimeout) { served.request("hang") }
    after = served.request("ping")["pid"]
    refute_equal before, after
  end

  def test_a_helper_that_dies_mid_request_is_an_error_and_is_replaced
    served = helper
    assert_raises(Wrangle::DriverError) { served.request("die") }
    assert_equal "ping", served.request("ping")["op"]
  end

  def test_only_the_safe_environment_reaches_the_helper
    keys = helper(environment: { "PATH" => ENV.fetch("PATH", nil), "HOME" => Dir.home }).request("env")["keys"]
    refute_includes keys, "ANTHROPIC_API_KEY"
    refute_includes keys, "JEV_API_KEY"
  end

  def test_close_stops_the_helper
    served = helper
    served.request("ping")
    runner = served.instance_variable_get(:@runner)
    pid = runner.pid
    served.close
    assert_raises(Errno::ESRCH) { Process.kill(0, pid) }
  end

  def test_a_request_must_be_one_line
    runner = Wrangle::MacOSHelper::ServerRunner.new(command: [@fake], environment: {})
    assert_raises(ArgumentError) { runner.call("{\n}") }
  end

  def test_a_given_command_runs_once_per_request
    one_shot = Wrangle::MacOSHelper.new(command: [@fake], environment: {})
    assert_kind_of Wrangle::MacOSHelper::Runner, one_shot.instance_variable_get(:@runner)
  end
end
