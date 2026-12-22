# frozen_string_literal: true

require "fileutils"
require "json"

# Films a quick-suite run on the Omarchy guest: its screen as JPEG frames over ssh, and beside them what the
# agent did and when, for osworld/film.py to draw. Both are stamped by this Mac's clock as they arrive.
class Film
  SCRIPT = File.expand_path("osworld/film.py", __dir__)
  # A full frame takes grim about 25 ms, so ten or so a second cost the guest little. The loop ends when
  # ssh goes away and grim has nowhere to write.
  CAPTURE = "while grim -c -t jpeg -q 80 -; do sleep 0.055; done"
  # Where `wrangle vnc` remembers the pointer: a click by ref does not say where it landed.
  STATE = File.expand_path("~/.wrangle/vnc/#{OmarchyGuest::VNC.tr(":", "_")}.json")

  def initialize(dir, python:, capture:)
    @dir = dir
    @python = python
    FileUtils.mkdir_p(dir)
    @events = File.open(File.join(dir, "events.jsonl"), "w")
    frames, writer = IO.pipe
    @capture = spawn(*capture, out: writer, err: File::NULL, in: File::NULL, pgroup: true)
    @recorder = spawn(python, SCRIPT, "record", dir, in: frames, err: File.join(dir, "record.log"))
    [frames, writer].each(&:close)
  end

  def note(kind, **facts)
    @events.puts(JSON.generate({ "t" => Time.now.to_f, "kind" => kind }.merge(facts.transform_keys(&:to_s))))
    @events.flush
  end

  # One line of pi's event stream, as it arrives.
  def line(text)
    return unless text.start_with?('{"type":"tool_execution_start"', '{"type":"message_end"')

    event = JSON.parse(text)
    return note("tool", tool: event["toolName"], args: event["args"]) if event["type"] == "tool_execution_start"
    return unless event.dig("message", "role") == "toolResult"

    words = Array(event.dig("message", "content")).filter_map { _1["text"] }.join("\n")
    note("reply", text: words, point: pointer)
  rescue JSON::ParserError
    nil
  end

  def stop
    Process.kill("TERM", -@capture)
    [@capture, @recorder].each { Process.wait(_1) }
    @events.close
  rescue Errno::ESRCH, Errno::ECHILD
    @events.close
  end

  def render(path)
    system(@python, SCRIPT, "render", @dir, path) ? path : raise("the film could not be drawn from #{@dir}")
  end

  private

  def pointer
    JSON.parse(File.read(STATE)).values_at("pointerX", "pointerY").then { _1.all? ? _1 : nil }
  rescue SystemCallError, JSON::ParserError
    nil
  end
end
