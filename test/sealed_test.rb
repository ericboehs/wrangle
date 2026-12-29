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
    # The same size, so only the time tells, and Linux may stamp files by a clock tick of up to 10 ms.
    sleep 0.02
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

  # A folder above holds a changed file when the check begins, the sealed one while it is read, and then the changed
  # one again. Neither file's own stamp changes by that.
  def test_a_file_swapped_during_the_check_is_not_taken_for_the_sealed_one
    here, kept, evil = %w[in kept evil].map { File.join(@dir, _1) }
    { here => "good", evil => "evil" }.each do |folder, text|
      FileUtils.mkdir_p(folder)
      File.write(File.join(folder, "a.rb"), text)
    end
    file = File.join(here, "a.rb")
    ENV["WRANGLE_SEAL"] = JSON.generate(files: { file => Wrangle::Sealed.digest(file) })
    Wrangle::Sealed.unchanged!
    move = ->(*pairs) { pairs.each { |from, to| File.rename(from, to) } }
    move.call([here, kept], [evil, here])
    real = File.method(:open)
    swap = lambda do |path, *rest, &block|
      move.call([here, evil], [kept, here])
      real.call(path, *rest, &block).tap { move.call([here, kept], [evil, here]) }
    end
    swapping(swap) { Wrangle::Sealed.unchanged! }
    assert_equal "evil", File.read(file)
    assert_raises(Wrangle::DriverError) { Wrangle::Sealed.unchanged! }
  end

  def swapping(swap)
    File.define_singleton_method(:open) { |*args, &block| swap.call(*args, &block) }
    yield
  ensure
    File.singleton_class.remove_method(:open)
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
