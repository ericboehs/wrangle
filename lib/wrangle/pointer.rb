# frozen_string_literal: true

require "open3"
require "tmpdir"
require_relative "swift_tool"

module Wrangle
  # Shows a person watching where Wrangle is about to act by gliding a pointer there first
  # (WRANGLE_SHOW_POINTER=1; WRANGLE_POINTER_MS sets the glide, default 350). The pointer is the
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

    def enabled?(env = ENV) = env["WRANGLE_SHOW_POINTER"] == "1"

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

    # Before a Safari action: glide to the control (located by the block, read-only), ripple for a
    # click, caption typed text or a key. Best effort: the action never waits on or fails for it.
    def show_web(observed, text, env: ENV)
      return unless enabled?(env)

      point = observed["node"].nil? ? nil : yield
      if point && point["status"] == "ok"
        glide(point["x"], point["y"], env:)
        click(point["x"], point["y"], env:) if %w[click select fill].include?(observed["kind"])
      end
      keys(caption(text, secret: point.nil? || point["secret"] != false), env:) if observed["kind"] == "fill"
      keys(key_name(observed["key"]), env:) if observed["kind"] == "key"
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

    def milliseconds(env = ENV) = Integer(env.fetch("WRANGLE_POINTER_MS", "350"), exception: false) || 350

    # The overlay animates its own pointer; the action waits out the glide so it lands after it.
    def overlay_glide(x, y, env: ENV)
      sent = signal("move #{x.round} #{y.round} #{milliseconds(env)}", env:)
      sleep(milliseconds(env) / 1000.0) if sent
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
