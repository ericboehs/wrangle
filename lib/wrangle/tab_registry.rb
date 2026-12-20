# frozen_string_literal: true

require "fileutils"
require "securerandom"

module Wrangle
  # Which tabs in a Wrangle window are Wrangle's own lookup tabs. Each Safari session runs in its own
  # process with its own bridge, so the session that opened a window cannot see that another session
  # opened a tab in it. A tab session records itself here (by its pid) before its tab exists and
  # removes the record after the tab is gone, so the window's sessions always count at least every
  # Wrangle tab. A tab beyond that count is the user's, which means the user has reclaimed the window.
  module TabRegistry
    module_function

    def root = File.join(ENV["WRANGLE_HOME"] || File.join(Dir.home, ".wrangle"), "tabs")

    def register(window_id)
      dir = File.join(root, window_id.to_s)
      FileUtils.mkdir_p(dir, mode: 0o700)
      path = File.join(dir, "#{Process.pid}-#{SecureRandom.hex(4)}")
      File.write(path, "", perm: 0o600)
      path
    end

    def unregister(path)
      File.unlink(path) if path
    rescue Errno::ENOENT
      nil
    end

    # Records whose process is gone are left over from a crash; they count for nothing.
    def count(window_id)
      Dir.glob(File.join(root, window_id.to_s, "*")).count { |path| alive?(path) }
    end

    def alive?(path)
      pid = File.basename(path).split("-").first.to_i
      pid.positive? && Process.kill(0, pid) && true
    rescue Errno::ESRCH
      false
    rescue Errno::EPERM
      true
    end
  end
end
