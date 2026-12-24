# frozen_string_literal: true

require "digest"
require "fileutils"
require "open3"

require_relative "errors"
require_relative "sealed"

module Wrangle
  # Runs one of Wrangle's small Swift programs. Each is compiled once and cached under the digest of
  # its source, so an edit rebuilds it and nothing else does. Without swiftc it falls back to
  # interpreting the script, which is slower but works.
  module SwiftTool
    SWIFTC = "/usr/bin/swiftc"
    SWIFT = "/usr/bin/swift"

    module_function

    def command(source)
      name = File.basename(source, ".swift")
      sealed = Sealed.tool(name)
      return [sealed] if sealed

      binary = File.join(cache_dir, "#{name}-#{Digest::SHA256.file(source).hexdigest[0, 16]}")
      return [binary] if File.executable?(binary)
      raise Unsupported, "this needs Swift at #{SWIFT}, so it works on macOS only for now" unless available?
      return [SWIFT, source] unless File.executable?(SWIFTC)

      FileUtils.mkdir_p(cache_dir)
      # Parallel first calls must not rename another thread's in-progress build.
      staged = "#{binary}.#{Process.pid}.#{Thread.current.object_id}"
      _, status = Open3.capture2e(SWIFTC, "-O", source, "-o", staged)
      return [SWIFT, source] unless status.success?

      File.rename(staged, binary)
      [binary]
    end

    def available? = File.executable?(SWIFT) || File.executable?(SWIFTC)

    def cache_dir = File.join(ENV["WRANGLE_HOME"] || File.join(Dir.home, ".wrangle"), "bin")
  end
end
