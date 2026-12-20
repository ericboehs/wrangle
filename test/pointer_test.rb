# frozen_string_literal: true

require "test_helper"

class PointerTest < Minitest::Test
  def test_off_unless_asked
    refute Wrangle::Pointer.enabled?({})
    refute Wrangle::Pointer.glide(10, 10, env: {})
    assert Wrangle::Pointer.enabled?({ "WRANGLE_SHOW_POINTER" => "1" })
  end

  def test_glide_duration_defaults_and_reads_the_env
    assert_equal 350, Wrangle::Pointer.milliseconds({})
    assert_equal 120, Wrangle::Pointer.milliseconds({ "WRANGLE_POINTER_MS" => "120" })
    assert_equal 350, Wrangle::Pointer.milliseconds({ "WRANGLE_POINTER_MS" => "fast" })
  end

  def test_a_point_that_is_not_a_number_is_never_glided_to
    refute Wrangle::Pointer.glide("10", nil, env: { "WRANGLE_SHOW_POINTER" => "1" })
  end

  def test_the_helper_receives_only_the_pointer_settings_beyond_the_basics
    assert_includes Wrangle::MacOSHelper::SAFE_ENV, "WRANGLE_SHOW_POINTER"
    refute(Wrangle::MacOSHelper::SAFE_ENV.any? { _1.match?(/KEY|TOKEN|SECRET/) })
  end
end

class PointerWebTest < Minitest::Test
  ON = { "WRANGLE_SHOW_POINTER" => "1", "WRANGLE_OVERLAY_FIFO" => "/nonexistent/fifo" }.freeze

  def test_show_web_locates_only_when_enabled_and_never_raises
    located = false
    Wrangle::Pointer.show_web({ "node" => 3, "kind" => "click" }, nil, env: {}) { located = true }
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
  def test_the_glide_moves_the_overlay_pointer_and_waits_for_it
    Dir.mktmpdir do |dir|
      path = File.join(dir, "overlay")
      File.mkfifo(path)
      File.open(path, File::RDONLY | File::NONBLOCK) do |reader|
        env = ON.merge("WRANGLE_OVERLAY_FIFO" => path, "WRANGLE_POINTER_MS" => "40")
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        assert Wrangle::Pointer.glide(10.4, 20.6, env:)
        assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :>=, 0.035
        assert_equal "move 10 21 40\n", reader.read_nonblock(128)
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
