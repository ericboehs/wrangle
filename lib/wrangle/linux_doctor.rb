# frozen_string_literal: true

require "json"

module Wrangle
  # `wrangle doctor` on a Linux desktop: what can be driven from here, and what to do about the rest.
  class LinuxDoctor
    def initialize(cdp: nil, atspi: Atspi.new, ocr: ScreenText.new, speech: -> { Voxtype.check },
                   panel: -> { VoiceHud.check })
      @cdp = cdp
      @atspi = atspi
      @ocr = ocr
      @speech = speech
      @panel = panel
    end

    # Ready when anything at all can be driven: apps and Chromium do not need each other.
    def report
      checks = [apps, chromium, vnc, text]
      { "platform" => "linux", "ready" => checks.any? { _1["state"] == "ok" },
        "checks" => checks + [voice("voice speech", @speech), voice("voice panel", @panel)] }
    end

    private

    def check(name, state, note) = { "name" => name, "state" => state, "note" => note }

    def apps
      reply = @atspi.apps
      return check("apps (atspi)", "off", "accessibility is off; run: wrangle atspi enable") unless reply["enabled"]

      check("apps (atspi)", "ok", "#{reply["apps"].length} apps can be read")
    rescue Error => e
      check("apps (atspi)", "no", e.message)
    end

    def chromium
      unless @cdp
        return check("chromium", "off", "start it with --remote-debugging-port=9222 and set WRANGLE_CDP=127.0.0.1:9222")
      end

      version = JSON.parse(Cdp::Http.new(Cdp::Endpoint.new(@cdp), timeout: 3).get("/json/version").body)
      check("chromium", "ok", "#{version["Browser"]} at #{@cdp}")
    rescue Error, ArgumentError, JSON::ParserError, SystemCallError => e
      check("chromium", "no", "#{@cdp}: #{e.message}")
    end

    # Optional: only `wrangle here click-text` and "click NAME" in `wrangle do` need it.
    def text = check("click by name", *@ocr.check)

    # Optional: only `wrangle voice` needs them.
    def voice(name, probe) = check(name, *probe.call)

    def vnc = check("vnc, do", "no", "need Swift, so macOS only for now")
  end
end
