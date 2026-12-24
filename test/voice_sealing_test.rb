# frozen_string_literal: true

require "test_helper"

class VoiceSealingTest < Minitest::Test
  def setup
    super
    skip "macOS only" unless Wrangle::VoiceCommand.mac?
    @sealing = Object.new.extend(Wrangle::VoiceSealing)
    @sealing.define_singleton_method(:voice_tools) { { "wrangle-vnc" => "/bin/ls" } }
  end

  def test_seals_ruby_its_library_the_gem_and_the_tools
    seal = @sealing.seal
    files = seal[:files]
    covered = ->(path) { files.keys.any? { path == _1 || path.start_with?("#{_1}/") } }
    folders = RbConfig::CONFIG.values_at("rubylibdir", "sitelibdir")
    [seal[:ruby], seal[:wrangle], "/bin/ls", Wrangle::AgentCommand::EXTENSION,
     Wrangle::Sealed.method(:tool).source_location.first, *folders].each do |path|
      assert covered.call(path), "#{path} is not sealed"
    end
    assert_equal RbConfig.ruby, seal[:ruby]
    assert_equal Wrangle::Sealed.digest("/bin/ls"), files["/bin/ls"]
  end

  # Otherwise every shell and folder with another PATH would mean a new signature.
  def test_the_path_is_kept_while_it_still_finds_node
    Dir.mktmpdir do |dir|
      FileUtils.touch(File.join(dir, "node"))
      File.chmod(0o755, File.join(dir, "node"))
      assert_equal dir, @sealing.still_good(dir, now: "/new")
      assert_equal dir, @sealing.still_good("/gone", now: dir)
      assert_equal "/old", @sealing.still_good("/old", now: "/new")
      assert_equal "/new", @sealing.still_good(nil, now: "/new")
    end
  end

  def test_libraries_macos_does_not_protect_are_found
    assert_nil @sealing.library("/usr/lib/libSystem.B.dylib", "/x/ruby")
    assert_equal "/bin/ls", @sealing.library("@loader_path/ls", "/bin/x")
    assert_output(nil, /cannot find .*gone.dylib/) { @sealing.library("@rpath/gone.dylib", "/bin/x") }
    assert_output(nil, "") { @sealing.library("@rpath/x.dylib", "/bin/x.dylib") }
  end
end
