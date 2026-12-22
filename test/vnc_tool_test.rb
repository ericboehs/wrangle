# frozen_string_literal: true

require "open3"
require "test_helper"

class VncToolTest < Minitest::Test
  EXE = File.expand_path("../exe/wrangle", __dir__)
  LIB = File.expand_path("../lib", __dir__)

  def setup
    super
    @tmpdir = Dir.mktmpdir("wrangle-vnc-test")
  end

  def teardown
    FileUtils.remove_entry(@tmpdir) if @tmpdir && File.directory?(@tmpdir)
    super
  end

  # The gem leaves out the Swift tests, and up to 0.9.0 the package could not be built without them.
  def test_the_swift_package_loads_from_the_files_the_gem_ships
    swift = ENV["PATH"].split(File::PATH_SEPARATOR).map { |dir| File.join(dir, "swift") }.find { |f| File.executable?(f) }
    skip "needs swift" unless swift

    root = File.expand_path("..", __dir__)
    shipped = Dir.chdir(root) { Gem::Specification.load("wrangle.gemspec").files }.grep(%r{\Avnc/})
    shipped.each do |file|
      FileUtils.mkdir_p(File.dirname(File.join(@tmpdir, file)))
      FileUtils.cp(File.join(root, file), File.join(@tmpdir, file))
    end
    output, status = Open3.capture2e(swift, "package", "--package-path", File.join(@tmpdir, "vnc"), "describe")

    assert_predicate status, :success?, output[0, 500]
  end

  def test_a_build_error_is_cut_to_a_readable_length
    tail = Wrangle::VncTool.failure_tail("", "error: overlapping sources: #{"/a/long/path.swift, " * 200}")

    assert_operator tail.length, :<, 320
    assert tail.start_with?("error: overlapping sources")
  end

  def success_status(success)
    Struct.new(:ok) { def success? = self[:ok] }.new(success)
  end

  def with_run_build(builder = nil, &block)
    original = Wrangle::VncTool.method(:run_build)
    callable = builder || block
    Wrangle::VncTool.define_singleton_method(:run_build) { |path, scratch| callable.call(path, scratch) }
    yield
  ensure
    Wrangle::VncTool.define_singleton_method(:run_build, original)
  end

  def write_package(dir, source: "print(1)\n", manifest: "// manifest\n")
    FileUtils.mkdir_p(File.join(dir, "Sources"))
    File.write(File.join(dir, "Sources", "A.swift"), source)
    File.write(File.join(dir, "Package.swift"), manifest)
  end

  def test_cache_key_covers_swift_sources_and_the_manifest
    first = File.join(@tmpdir, "one")
    second = File.join(@tmpdir, "two")
    write_package(first)
    write_package(second)
    key = Wrangle::VncTool.cache_key(first)
    assert_match(/\A[0-9a-f]{16}\z/, key)
    assert_equal key, Wrangle::VncTool.cache_key(second), "identical packages share a cache key"

    File.write(File.join(first, "Sources", "A.swift"), "print(2)\n")
    refute_equal key, Wrangle::VncTool.cache_key(first), "a Swift edit changes the key"

    write_package(second, manifest: "// changed\n")
    refute_equal key, Wrangle::VncTool.cache_key(second), "a manifest edit changes the key"

    third = File.join(@tmpdir, "three")
    write_package(third)
    File.write(File.join(third, "Sources", "B.swift"), "print(3)\n")
    refute_equal key, Wrangle::VncTool.cache_key(third), "a new Swift file changes the key"
  end

  def test_build_command_is_the_release_swiftpm_product_build
    assert_equal [
      "/usr/bin/swift", "build", "-c", "release", "--package-path", "/tmp/pkg",
      "--scratch-path", "/tmp/cache/.build-vnc", "--product", "wrangle-vnc"
    ], Wrangle::VncTool.build_command("/tmp/pkg", "/tmp/cache/.build-vnc")
  end

  def test_cached_binary_is_returned_without_building
    package = File.join(@tmpdir, "pkg")
    cache = File.join(@tmpdir, "cache")
    write_package(package)
    FileUtils.mkdir_p(cache)
    binary = Wrangle::VncTool.binary_path(Wrangle::VncTool.cache_key(package), cache: cache)
    File.write(binary, "#!/bin/sh\nexit 0\n")
    File.chmod(0o755, binary)

    with_run_build(->(_, _) { flunk("a cached binary must not rebuild") }) do
      assert_equal binary, Wrangle::VncTool.binary(package_path: package, cache: cache)
    end
  end

  def test_build_copies_the_binary_into_the_cache_and_only_runs_once
    package = File.join(@tmpdir, "pkg")
    cache = File.join(@tmpdir, "cache")
    write_package(package)
    calls = 0
    builder = lambda do |_path, scratch|
      calls += 1
      built = File.join(scratch, "release", "wrangle-vnc")
      FileUtils.mkdir_p(File.dirname(built))
      File.write(built, "#!/bin/sh\necho built\n")
      File.chmod(0o755, built)
      ["", "", success_status(true)]
    end

    with_run_build(builder) do
      binary = Wrangle::VncTool.binary(package_path: package, cache: cache)
      assert File.executable?(binary)
      assert_includes File.read(binary), "echo built"
      assert_equal binary, Wrangle::VncTool.binary(package_path: package, cache: cache)
      assert_equal 1, calls
    end
  end

  def test_concurrent_first_builds_serialize_on_the_lock
    package = File.join(@tmpdir, "pkg")
    cache = File.join(@tmpdir, "cache")
    write_package(package)
    calls = 0
    mutex = Mutex.new
    builder = lambda do |_path, scratch|
      mutex.synchronize { calls += 1 }
      sleep 0.1
      built = File.join(scratch, "release", "wrangle-vnc")
      FileUtils.mkdir_p(File.dirname(built))
      File.write(built, "#!/bin/sh\nexit 0\n")
      File.chmod(0o755, built)
      ["", "", success_status(true)]
    end

    with_run_build(builder) do
      results = Array.new(2) do
        Thread.new { Wrangle::VncTool.binary(package_path: package, cache: cache) }
      end.map(&:value)
      assert_equal 1, results.uniq.length
      assert_equal 1, calls, "the second waiter reuses the first build"
    end
  end

  def test_a_failed_build_raises_with_the_tail_of_its_output
    package = File.join(@tmpdir, "pkg")
    cache = File.join(@tmpdir, "cache")
    write_package(package)

    with_run_build(->(_, _) { ["", "error: something broke\n", success_status(false)] }) do
      error = assert_raises(Wrangle::DriverError) do
        Wrangle::VncTool.binary(package_path: package, cache: cache)
      end
      assert_includes error.message, "swift build failed"
      assert_includes error.message, "something broke"
    end
  end

  def test_wrangle_vnc_passes_arguments_through_and_returns_the_exit_code
    home = File.join(@tmpdir, "home")
    cache = File.join(home, "bin")
    FileUtils.mkdir_p(cache)
    binary = Wrangle::VncTool.binary_path(Wrangle::VncTool.cache_key, cache: cache)
    File.write(binary, <<~SH)
      #!/bin/sh
      printf 'args: %s\\n' "$*"
      exit "${FAKE_VNC_EXIT:-0}"
    SH
    File.chmod(0o755, binary)

    out, status = Open3.capture2e(
      { "WRANGLE_HOME" => home }, RbConfig.ruby, "--disable-gems", "-I", LIB, EXE,
      "vnc", "info", "--endpoint", "127.0.0.1:5912", "--password-file", "/tmp/pass"
    )
    assert_equal 0, status.exitstatus
    assert_includes out, "args: info --endpoint 127.0.0.1:5912 --password-file /tmp/pass"

    out, status = Open3.capture2e(
      { "WRANGLE_HOME" => home, "FAKE_VNC_EXIT" => "5" }, RbConfig.ruby, "--disable-gems", "-I", LIB, EXE,
      "vnc", "screenshot", "/tmp/out.png"
    )
    assert_equal 5, status.exitstatus
    assert_includes out, "args: screenshot /tmp/out.png"
  end

  def test_wrangle_vnc_steps_passes_the_batch_and_exit_one_through
    home = File.join(@tmpdir, "home")
    cache = File.join(home, "bin")
    FileUtils.mkdir_p(cache)
    binary = Wrangle::VncTool.binary_path(Wrangle::VncTool.cache_key, cache: cache)
    File.write(binary, <<~SH)
      #!/bin/sh
      printf 'args: %s\n' "$*"
      exit "${FAKE_VNC_EXIT:-0}"
    SH
    File.chmod(0o755, binary)

    batch = '[{"action":"click","ref":2}]'
    out, status = Open3.capture2e(
      { "WRANGLE_HOME" => home, "FAKE_VNC_EXIT" => "1" }, RbConfig.ruby, "--disable-gems", "-I", LIB, EXE,
      "vnc", "steps", "--batch", batch, "--observe", "--shot", "/tmp/s.png"
    )
    assert_equal 1, status.exitstatus
    assert_includes out, "args: steps --batch #{batch} --observe --shot /tmp/s.png"
  end

  def test_help_documents_the_vnc_command
    out, status = Open3.capture2e(RbConfig.ruby, "--disable-gems", "-I", LIB, EXE, "--help")
    assert_equal 0, status.exitstatus
    assert_includes out, "wrangle vnc ARGS..."
  end
end
