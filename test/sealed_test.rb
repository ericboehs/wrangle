# frozen_string_literal: true

require "test_helper"

# What Wrangle's own commands do when Wrangle Voice started them, told by WRANGLE_SEAL.
class SealedTest < Minitest::Test
  FIXTURES = File.expand_path("fixtures", __dir__)

  def setup
    super
    @dir = Dir.mktmpdir
    @tool = File.join(@dir, "tool")
    File.write(@tool, "tool")
    @before = ENV.to_h
    ENV["WRANGLE_SEAL"] = JSON.generate(tools: { "wrangle-vnc" => @tool, "outside" => @tool },
                                        files: [@tool, @dir].to_h { [_1, Wrangle::Sealed.digest(_1)] })
    ENV["WRANGLE_OUTSIDE"] = JSON.generate("PATH" => "/user/bin")
    Wrangle::Sealed.instance_variable_set(:@stamps, nil)
  end

  def teardown
    ENV.replace(@before)
    Wrangle::Sealed.instance_variable_set(:@stamps, nil)
    FileUtils.remove_entry(@dir)
    super
  end

  # The app computes the same in Swift (SealTests.swift).
  def test_a_digest_covers_names_contents_and_links_but_no_hidden_file
    assert_equal File.read(File.join(FIXTURES, "sealed.sha256")), Wrangle::Sealed.digest(File.join(FIXTURES, "sealed"))
    before = Wrangle::Sealed.digest(@dir)
    File.write(File.join(@dir, ".swp"), "x")
    assert_equal before, Wrangle::Sealed.digest(@dir)
    File.write(File.join(@dir, "json.rb"), "x")
    refute_equal before, Wrangle::Sealed.digest(@dir)
    assert_equal "absent", Wrangle::Sealed.digest(File.join(@dir, "gone"))
  end

  def test_only_the_sealed_tools_run_and_nothing_is_compiled
    assert_equal @tool, Wrangle::VncTool.binary
    assert_raises(Wrangle::DriverError) { Wrangle::SwiftTool.command("/x/overlay.swift") }
    File.write(@tool, "evil")
    error = assert_raises(Wrangle::DriverError) { Wrangle::VncTool.binary }
    assert_match(/run `wrangle voice` again/, error.message)
    ENV.delete("WRANGLE_SEAL")
    assert_nil Wrangle::Sealed.tool("wrangle-vnc")
  end

  def test_a_change_after_the_start_is_noticed
    2.times { Wrangle::Sealed.unchanged! }
    File.write(@tool, "evil")
    assert_raises(Wrangle::DriverError) { Wrangle::Sealed.unchanged! }
  end

  # An editor's swap file, or an edit taken back.
  def test_a_file_that_is_as_it_was_is_no_change
    Wrangle::Sealed.unchanged!
    File.write(File.join(@dir, ".tool.swp"), "x")
    Wrangle::Sealed.unchanged!
    File.write(@tool, "tool")
    Wrangle::Sealed.unchanged!
    # The new stamps are kept, so the contents are not read again.
    now = [@tool, @dir].to_h { [_1, Wrangle::Sealed.stamp(_1)] }
    assert_equal now, Wrangle::Sealed.instance_variable_get(:@stamps)
  end

  # pi and the relay: through the tool that gives up the permissions, with the user's environment and none of ours.
  def test_programs_of_others_run_outside
    assert_equal [{ "PATH" => "/user/bin", "A" => "1" }, [@tool, "/bin/sh", "-c"], { unsetenv_others: true }],
                 Wrangle::Sealed.outside("/bin/sh", "-c", env: { "A" => "1" })
    assert_raises(Errno::ENOENT) { Wrangle::Sealed.outside("pi") }
    ENV.delete("WRANGLE_SEAL")
    assert_equal [{}, %w[pi x], {}], Wrangle::Sealed.outside("pi", "x")
  end
end
