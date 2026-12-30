# frozen_string_literal: true

require "test_helper"

class PointerTest < Minitest::Test
  def test_on_unless_disabled
    assert Wrangle::Pointer.enabled?({})
    refute Wrangle::Pointer.enabled?({ "WRANGLE_SHOW_POINTER" => "0" })
    assert Wrangle::Pointer.enabled?({ "WRANGLE_SHOW_POINTER" => "1" })
  end

  def test_glide_duration_defaults_and_reads_the_env
    assert_equal 0, Wrangle::Pointer.milliseconds({})
    assert_equal 120, Wrangle::Pointer.milliseconds({ "WRANGLE_POINTER_MS" => "120" })
    assert_equal 0, Wrangle::Pointer.milliseconds({ "WRANGLE_POINTER_MS" => "fast" })
  end

  def test_a_point_that_is_not_a_number_is_never_glided_to
    refute Wrangle::Pointer.glide("10", nil, env: { "WRANGLE_SHOW_POINTER" => "1" })
  end

  def test_the_helper_receives_only_the_pointer_settings_beyond_the_basics
    assert_includes Wrangle::MacOSHelper::SAFE_ENV, "WRANGLE_SHOW_POINTER"
    assert_includes Wrangle::MacOSHelper::SAFE_ENV, "WRANGLE_POINTER_WAIT"
    refute(Wrangle::MacOSHelper::SAFE_ENV.any? { _1.match?(/KEY|TOKEN|SECRET/) })
  end
end

class PointerAutostartTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir
    @path = File.join(@dir, "overlay")
    @env = { "WRANGLE_OVERLAY_FIFO" => @path }
    @children = []
  end

  def teardown
    @children.each(&:close)
    FileUtils.remove_entry(@dir)
  end

  def spawn(*args, **options)
    assert_equal @path, args.last
    assert options.fetch(:pgroup)
    @children << options.keys.grep(File).first.dup
    123
  end

  def detach(pid) = assert_equal(123, pid)

  def test_one_child_during_compile_then_restart_after_exit
    2.times { Wrangle::Pointer.autostart(env: @env, process: self) }
    assert_equal 1, @children.size
    assert_equal "123\n", File.read("#{@path}.pid")
    @children.first.close
    File.mkfifo(@path)
    Wrangle::Pointer.autostart(env: @env, process: self)
    assert_equal 2, @children.size
  end

  # Under Wrangle Voice it goes through the tool that gives up the app's permissions, which it does not need.
  def test_the_overlay_runs_without_the_voice_apps_permissions
    tools = { "overlay" => "/bin/ls", "outside" => "/bin/cat" }
    before = ENV.to_h
    ENV.update("WRANGLE_SEAL" => JSON.generate(tools:, files: tools.values.to_h { [_1, Wrangle::Sealed.digest(_1)] }),
               "WRANGLE_OUTSIDE" => JSON.generate("A" => "1"), "WRANGLE_OVERLAY_IDLE" => "0")
    assert_equal [{ "A" => "1", "WRANGLE_OVERLAY_IDLE" => "0" }, ["/bin/cat", "/bin/ls", "/x"],
                  { unsetenv_others: true }], Wrangle::Pointer.overlay_command("/x")
  ensure
    ENV.replace(before)
  end

  def test_opening_and_placing_have_nothing_to_draw
    steps = [{ "action" => "open" }, { "action" => "place" }]
    Wrangle::Pointer.show_here(steps:, env: @env, process: self)
    Wrangle::Pointer.show_here(steps: [{ "action" => "settings" }], env: @env, process: self)
    assert_empty @children

    steps << { "action" => "key" }
    Wrangle::Pointer.show_here(steps:, env: @env, process: self)
    assert_equal 1, @children.size
  end

  # this-mac waits for an overlay only when this very request started it.
  def test_a_request_says_whether_it_started_the_overlay
    Wrangle::Pointer.show_here(env: @env, process: self)
    assert_equal "1", @env.delete("WRANGLE_OVERLAY_STARTING")
    Wrangle::Pointer.show_here(env: @env, process: self)
    refute @env.key?("WRANGLE_OVERLAY_STARTING")
    @children.first.close
    Wrangle::Pointer.show_here(env: @env.merge!("WRANGLE_SHOW_POINTER" => "0"), process: self)
    refute @env.key?("WRANGLE_OVERLAY_STARTING")
  end

  def test_no_spawn_when_disabled_or_already_reading
    %w[WRANGLE_SHOW_POINTER WRANGLE_OVERLAY_AUTOSTART].each do |key|
      Wrangle::Pointer.autostart(env: @env.merge(key => "0"), process: self)
    end
    File.mkfifo(@path)
    File.open(@path, File::RDONLY | File::NONBLOCK) { Wrangle::Pointer.autostart(env: @env, process: self) }
    assert_empty @children
  end
end

class PointerWebTest < Minitest::Test
  ON = { "WRANGLE_SHOW_POINTER" => "1", "WRANGLE_OVERLAY_FIFO" => "/nonexistent/fifo" }.freeze

  def test_show_web_locates_only_when_enabled_and_never_raises
    located = false
    Wrangle::Pointer.show_web({ "node" => 3, "kind" => "click" }, nil, env: { "WRANGLE_SHOW_POINTER" => "0" }) { located = true }
    refute located
    Wrangle::Pointer.show_web({ "node" => 3, "kind" => "click" }, nil, env: ON) { raise "page gone" }
  end

  def test_fill_captions_only_the_character_count_and_rejects_symlinks
    Dir.mktmpdir do |dir|
      path = File.join(dir, "overlay")
      File.mkfifo(path)
      File.symlink(path, "#{path}.link")
      File.open(path, File::RDONLY | File::NONBLOCK) do |reader|
        env = ON.merge("WRANGLE_OVERLAY_FIFO" => path)
        refute Wrangle::Pointer.click(1, 2, env: ON.merge("WRANGLE_OVERLAY_FIFO" => "#{path}.link"))
        Wrangle::Pointer.show_web({ "kind" => "fill" }, "private", env:)
        assert_equal "keys typed 7 chars\n", reader.read_nonblock(128)
      end
    end
  end

  # The glide moves the overlay's own pointer and never the user's cursor, unless asked to warp.
  def test_glide_only_waits_when_requested
    Dir.mktmpdir do |dir|
      path = File.join(dir, "overlay")
      File.mkfifo(path)
      File.open(path, File::RDONLY | File::NONBLOCK) do |reader|
        env = ON.merge("WRANGLE_OVERLAY_FIFO" => path, "WRANGLE_POINTER_MS" => "40")
        waits = []
        pointer = Object.new.extend(Wrangle::Pointer)
        pointer.define_singleton_method(:sleep) { |seconds| waits << seconds }
        assert pointer.send(:glide, 10.4, 20.6, env:)
        assert_empty waits
        assert_equal "move 10 21 40\n", reader.read_nonblock(128)
        assert pointer.send(:glide, 10, 21, env: env.merge("WRANGLE_POINTER_WAIT" => "1"))
        assert_equal [0.04], waits
      end
    end
  end

  def test_fill_shows_the_typed_text_unless_the_field_is_secret
    Dir.mktmpdir do |dir|
      path = File.join(dir, "overlay")
      File.mkfifo(path)
      File.open(path, File::RDONLY | File::NONBLOCK) do |reader|
        env = ON.merge("WRANGLE_OVERLAY_FIFO" => path)
        located = ->(secret) { { "status" => "ok", "x" => nil, "y" => nil, "secret" => secret } }
        Wrangle::Pointer.show_web({ "node" => 1, "kind" => "fill" }, "hello", env:) { located.call(false) }
        assert_equal "keys ⌨ hello\n", reader.read_nonblock(128).force_encoding("UTF-8")
        Wrangle::Pointer.show_web({ "node" => 1, "kind" => "fill" }, "hunter2", env:) { located.call(true) }
        assert_equal "keys typed 7 chars\n", reader.read_nonblock(128)
      end
    end
  end

  def test_key_names_read_like_keys
    assert_equal "⏎ Return", Wrangle::Pointer.key_name("Enter")
    assert_equal "F5", Wrangle::Pointer.key_name("F5")
  end
end
