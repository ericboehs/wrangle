# frozen_string_literal: true

require "digest"
require "fileutils"
require "open3"

module Wrangle
  # Builds and caches the `wrangle-vnc` Swift executable. The cache is keyed by a digest of the
  # package's Swift sources and Package.swift, so editing the package rebuilds it and nothing else
  # does. Concurrent first calls serialize on a lock and stage the copy before renaming it.
  module VncTool
    SWIFT = "/usr/bin/swift"
    ROOT = File.expand_path("../../vnc", __dir__)

    module_function

    def cache_dir = File.join(ENV["WRANGLE_HOME"] || File.join(Dir.home, ".wrangle"), "bin")

    def source_digest(package_path = ROOT)
      files = Dir.glob(File.join(package_path, "**", "*.swift")) + [File.join(package_path, "Package.swift")]
      digest = Digest::SHA256.new
      files.sort.each do |path|
        next unless File.file?(path)

        digest << path.delete_prefix(package_path) << "\0" << File.binread(path) << "\0"
      end
      digest.hexdigest
    end

    def cache_key(package_path = ROOT) = source_digest(package_path)[0, 16]

    def binary_path(key = cache_key, cache: cache_dir) = File.join(cache, "wrangle-vnc-#{key}")

    # SwiftPM's scratch directory lives in the cache, not in the package: an installed gem's own
    # directory may be read-only, and a build there would leave .build inside the gem.
    def scratch_path(cache = cache_dir) = File.join(cache, ".build-vnc")

    def build_command(package_path = ROOT, scratch = scratch_path)
      [SWIFT, "build", "-c", "release", "--package-path", package_path, "--scratch-path", scratch,
       "--product", "wrangle-vnc"]
    end

    def binary(package_path: ROOT, cache: cache_dir)
      sealed = Sealed.tool("wrangle-vnc")
      return sealed if sealed

      key = cache_key(package_path)
      binary = binary_path(key, cache: cache)
      return binary if File.executable?(binary)

      FileUtils.mkdir_p(cache)
      File.open("#{binary}.lock", File::RDWR | File::CREAT, 0o600) do |lock|
        lock.flock(File::LOCK_EX)
        return binary if File.executable?(binary)

        build(package_path, binary, scratch_path(cache))
      end
      binary
    end

    def build(package_path, binary, scratch)
      stdout, stderr, status = run_build(package_path, scratch)
      raise DriverError, "swift build failed: #{failure_tail(stdout, stderr)}" unless status.success?

      built = File.join(scratch, "release", "wrangle-vnc")
      raise DriverError, "swift build produced no wrangle-vnc binary" unless File.executable?(built)

      staged = "#{binary}.#{Process.pid}.#{Thread.current.object_id}"
      FileUtils.cp(built, staged)
      File.chmod(0o755, staged)
      File.rename(staged, binary)
    ensure
      FileUtils.rm_f(staged) if defined?(staged) && staged && File.exist?(staged)
    end

    def run_build(package_path, scratch)
      unless File.executable?(SWIFT)
        raise DriverUnavailable, "wrangle vnc and wrangle do need Swift at #{SWIFT}, so they run on macOS only for now"
      end

      Open3.capture3(*build_command(package_path, scratch))
    end

    def failure_tail(stdout, stderr)
      lines = "#{stdout}\n#{stderr}".lines.map(&:strip).reject(&:empty?)
      # One SwiftPM error can list every source file with its full path.
      lines.last(8).map { |line| line.length > 300 ? "#{line[0, 300]}..." : line }.join(" | ")
    end
  end
end
