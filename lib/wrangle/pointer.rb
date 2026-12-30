# frozen_string_literal: true

require "open3"
require "tmpdir"
require_relative "swift_tool"

module Wrangle
  # Shows a person watching where Wrangle is about to act by moving a pointer there first
  # (WRANGLE_SHOW_POINTER=0 disables it; WRANGLE_POINTER_MS makes it glide instead of jump). The pointer is the
  # overlay's own (a blue Mac arrow with a blue under-glow, hidden after 5s idle), so the user's
  # cursor never moves; WRANGLE_POINTER_WARP=1 warps the real cursor instead, as before. Either way
  # it is purely visual: no mouse event is posted, nothing hovers or clicks, and the point always
  # comes from the chosen ref's own frame, never from a model.
  module Pointer
    SOURCE = File.expand_path("macos/pointer.swift", __dir__)

    OVERLAY_FIFO = File.join(Dir.tmpdir, "wrangle-overlay.fifo").freeze
    KEY_NAMES = { "Enter" => "⏎ Return", "Escape" => "⎋ Escape", "ArrowDown" => "↓", "ArrowUp" => "↑",
                  "Tab" => "⇥ Tab" }.freeze

    module_function

    def enabled?(env = ENV) = env["WRANGLE_SHOW_POINTER"] != "0"

    # The child inherits the pid file lock across compilation and exec. A crash or idle exit
    # releases it automatically, even if the pid file and FIFO are left behind.
    def autostart(env: ENV, process: Process)
      return unless enabled?(env) && env["WRANGLE_OVERLAY_AUTOSTART"] != "0"

      path = env.fetch("WRANGLE_OVERLAY_FIFO", OVERLAY_FIFO)
      File.open("#{path}.pid", File::WRONLY | File::CREAT | File::NOFOLLOW | File::NONBLOCK, 0o600) do |lock|
        next unless lock.stat.file? && lock.stat.uid == Process.uid && lock.stat.nlink == 1
        next unless lock.flock(File::LOCK_EX | File::LOCK_NB) && missing_reader?(path)

        pid = launch_overlay(path, lock, process)
        lock.truncate(0)
        lock.puts(pid)
        pid
      end
    rescue SystemCallError, IOError, DriverError
      nil
    end

    # For a request on this Mac (`wrangle do`, the voice agent), whose clicks and keys this-mac sends. When the
    # overlay had to be started, this-mac's first event waits a moment for it.
    def show_here(steps: nil, env: ENV, process: Process)
      return if steps&.all? { %w[open place settings].include?(_1["action"]) }

      env["WRANGLE_OVERLAY_STARTING"] = "1" if autostart(env:, process:)
    end

    def missing_reader?(path)
      File.open(path, File::WRONLY | File::NONBLOCK | File::NOFOLLOW) { false }
    rescue Errno::ENOENT, Errno::ENXIO
      true
    end

    def launch_overlay(path, lock, process)
      env, command, options = overlay_command(path)
      pid = process.spawn(env, *command, lock => lock, pgroup: true, in: File::NULL, out: File::NULL,
                                         err: File::NULL, **options)
      process.detach(pid)
      pid
    end

    # It only draws, and lives on after the request: under Wrangle Voice it runs without the app's permissions.
    def overlay_command(path)
      source = File.expand_path("macos/overlay.swift", __dir__)
      if Sealed.on?
        return Sealed.outside(*SwiftTool.command(source), path,
                              env: ENV.slice("WRANGLE_OVERLAY_CURSOR", "WRANGLE_OVERLAY_IDLE"))
      end

      launcher = 'require "wrangle/swift_tool"; exec(*Wrangle::SwiftTool.command(ARGV.shift), *ARGV)'
      [{}, [RbConfig.ruby, "-I#{File.expand_path("..", __dir__)}", "-e", launcher, source, path], {}]
    end

    # The overlay (macos/overlay.swift) draws a ripple for a click and a caption for keys. Writing
    # never blocks: with no overlay reading, the open fails and the event is dropped.
    def click(x, y, env: ENV)
      x.is_a?(Numeric) && y.is_a?(Numeric) && signal("click #{x.round} #{y.round}", env:)
    end

    def keys(text, env: ENV) = signal("keys #{text.to_s.gsub(/[\r\n]+/, " ")[0, 80]}", env:)

    def key_name(key) = KEY_NAMES.fetch(key.to_s, key.to_s)

    # What the overlay shows for typed text: the text itself, or only its length for a secret field
    # (or one Wrangle could not locate). The FIFO is private to this user (see signal).
    def caption(text, secret:)
      secret ? "typed #{text.to_s.grapheme_clusters.size} chars" : "⌨ #{text}"
    end

    # Before a Safari action: go to the control (located by the block, read-only), ripple for a
    # click, caption typed text or a key. Best effort: the action never waits on or fails for it.
    def show_web(observed, text, env: ENV)
      return unless enabled?(env)

      kind = observed["kind"]
      scroll = kind == "scroll"
      point = yield(scroll ? "viewport" : "locate") if scroll || observed["node"]
      if point && point["status"] == "ok"
        glide(point["x"], point["y"], env:)
        signal(observed["delta"].positive? ? "scroll down" : "scroll up", env:) if scroll
        click(point["x"], point["y"], env:) if %w[click select fill].include?(kind)
      end
      keys(caption(text, secret: point.nil? || point["secret"] != false), env:) if kind == "fill"
      keys(key_name(observed["key"]), env:) if kind == "key"
    rescue StandardError
      nil
    end

    def signal(line, env: ENV)
      return false unless enabled?(env)

      path = env.fetch("WRANGLE_OVERLAY_FIFO", OVERLAY_FIFO)
      File.open(path, File::WRONLY | File::NONBLOCK | File::NOFOLLOW) do |fifo|
        info = fifo.stat
        return false unless info.pipe? && info.uid == Process.uid

        fifo.write_nonblock("#{line}\n")
      end
      true
    rescue SystemCallError, IOError
      false
    end

    def milliseconds(env = ENV) = Integer(env.fetch("WRANGLE_POINTER_MS", "0"), exception: false) || 0

    # Only recordings normally wait for the overlay animation.
    def overlay_glide(x, y, env: ENV)
      sent = signal("move #{x.round} #{y.round} #{milliseconds(env)}", env:)
      sleep(milliseconds(env) / 1000.0) if sent && env["WRANGLE_POINTER_WAIT"] == "1"
      sent
    end

    # Never fails the action it decorates: a pointer that cannot move is just not shown.
    def glide(x, y, env: ENV)
      return false unless enabled?(env) && x.is_a?(Numeric) && y.is_a?(Numeric)
      return overlay_glide(x, y, env:) unless env["WRANGLE_POINTER_WARP"] == "1"

      _out, _err, status = Open3.capture3(*SwiftTool.command(SOURCE), x.round.to_s, y.round.to_s,
                                          milliseconds(env).to_s)
      status.success?
    rescue StandardError
      false
    end
  end
end
