# frozen_string_literal: true

require "fileutils"
require "tmpdir"

require_relative "annotator"
require_relative "secret_masking"
require_relative "text_recognizer"

module Wrangle
  # What an outer caller needs to step through a window itself: one action by ref, and a picture
  # with each candidate's ref drawn on its control.
  module DesktopStepping
    include SecretMasking

    # Providers take images up to 1568 px on the long side (Jev's limit; Claude's sweet spot).
    VISION_MAX_SIDE = 1568

    FRESH_REUSE_MS = 1500

    private

    def verified_observation
      @verified = nil
      started = monotonic
      yield.tap { |snapshot| @verified = [snapshot, started] }
    end

    def target_observation(proposal, snapshot)
      verified, verified_at = @verified
      @verified = nil # Consume before any delivery attempt, including native refusals.
      return fresh_observation unless verified_at && snapshot.equal?(verified) && !@view
      return fresh_observation unless proposal.dig("policy", "consequential") == false
      return fresh_observation unless snapshot["complete"] == true && !snapshot.dig("coverage", "truncated")
      return fresh_observation unless snapshot["revision"] == proposal["revision"]

      limit = ENV.fetch("WRANGLE_FRESH_REUSE_MS", FRESH_REUSE_MS).to_i
      (monotonic - verified_at) * 1000 < limit ? snapshot : fresh_observation
    end

    # One step by ref, for a caller choosing actions itself: bind the action to the current revision,
    # deliver it through the same execute path, then look again. A consequential action stops before
    # delivery unless the caller says the user approved exactly this step; the bound proposal is
    # returned so that approval can name it.
    def step(request)
      proposal = preview(request)
      approved = request["approve"] == true ||
                 !DesktopObservation.approval_rule(@observation, request["approve_operations"],
                                                   proposal.fetch("action")).nil?
      if proposal.dig("policy", "consequential") && !approved
        return { "status" => "approval_required", "proposal" => proposal,
                 "message" => "Nothing was sent. Ask the user to approve this exact action, then act again " \
                              "with approve." }
      end

      before = @observation
      receipt = execute({ "proposal_id" => proposal["proposal_id"], "approve" => approved }, before)
      return { "status" => "stopped", "receipt" => receipt } if receipt["terminal"]

      # The effect snapshot can populate the reply, but the next delivery must revalidate it.
      # A drilled view is reset to the whole window.
      @observation = verified_observation { @driver.observe(@scope) } unless receipt["after_revision"] && @view.nil?
      @view = nil
      compact(@observation, before).merge("receipt" => receipt, "status" => receipt["dispatch"])
    end

    # A picture of the attached window, right after a fresh look, with each candidate's ref drawn on
    # its control. The reply carries the same list, so the picture and the refs agree. Proposals
    # bound to the previous look are dropped, as a new observation would drop them.
    def screenshot(request)
      ensure_usable!
      raise Unsupported, "This desktop driver cannot take screenshots" unless @driver.respond_to?(:screenshot)

      path = request["path"].to_s
      path = File.join(File.dirname(@socket_path.to_s), "shots", "#{Time.now.strftime("%Y%m%d-%H%M%S")}.png") if
        path.empty?
      value = request["annotate"] == false ? nil : observe
      @proposals.clear
      shot = @driver.screenshot(@scope, path)
      masked = mask_window_secrets(path)
      return shot.merge("masked" => masked) unless value

      marked = path.sub(/(\.png)?\z/, "-refs.png")
      size = Annotator.png_size(path)
      drawn = Annotator.annotate(path, marked, desktop_boxes(shot["bounds"], size), size:)
      value.merge("path" => marked, "raw_path" => path, "marked" => drawn, "masked" => masked)
    end

    # Secrets the accessibility tree reported go into the vault first, so OCR masks them by value as
    # well as anything else on screen that looks like a key.
    def mask_window_secrets(path)
      vault.redact(@observation) if @observation
      mask_by_ocr(path)
    end

    # The window's text as a reader sees it, read off its pixels on this Mac. Accessibility trees miss
    # what apps draw themselves or bury in web views; this does not. It is evidence for reading only:
    # nothing in it is a target, and each line keeps its v-number and box for whoever looks next.
    def read_text(request)
      ensure_usable!
      raise Unsupported, "This desktop driver cannot read text from the screen" unless @driver.respond_to?(:screenshot)

      path = File.join(File.dirname(@socket_path.to_s), "shots", "text-#{Time.now.strftime("%Y%m%d-%H%M%S")}.png")
      @driver.screenshot(@scope, path)
      lines = TextRecognizer.lines(path)
      text = TextRecognizer.text(lines)
      offset = Integer(request["offset"] || 0)
      limit = Integer(request["limit"] || 20_000)
      { "source" => "ocr", "text" => text[offset, limit].to_s, "offset" => offset, "total" => text.length,
        "lines" => lines }
    ensure
      FileUtils.rm_f(path) if path
    end

    # The window as a vision decider sees it: the candidates' numbers drawn on, shrunk to fit a
    # provider's image limit, as a JPEG asset. The numbers are the same ones the choices carry.
    def vision_asset(observation)
      return nil unless @driver.respond_to?(:screenshot)

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      dir = Dir.mktmpdir("wrangle-vision")
      raw = File.join(dir, "screen.png")
      shot = @driver.screenshot(@scope, raw)
      vault.redact(observation)
      mask_by_ocr(raw) # the decider is a model too: it sees the window with its secrets covered
      size = Annotator.png_size(raw)
      marked = File.join(dir, "marked.png")
      Annotator.annotate(raw, marked, desktop_boxes(shot["bounds"], size, observation), size:)
      small = File.join(dir, "screen.jpg")
      system("/usr/bin/sips", "-Z", VISION_MAX_SIDE.to_s, "-s", "format", "jpeg", "-s", "formatOptions", "80",
             marked, "--out", small, out: File::NULL, err: File::NULL)
      raise DriverError, "Could not prepare the screenshot for the decider" unless File.size?(small)

      @log&.record("vision", "ms" => ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round,
                             "bytes" => File.size(small))
      { "type" => "image", "format" => "jpeg", "data_base64" => [File.binread(small)].pack("m0") }
    ensure
      FileUtils.rm_rf(dir) if dir
    end

    def desktop_boxes(window, size, observation = @observation)
      scale = size.first.to_f / window.fetch("width")
      observation["candidates"].each_with_index.filter_map do |candidate, index|
        bounds = @driver.respond_to?(:target_bounds) && @driver.target_bounds(candidate["ref"])
        next unless bounds

        { "ref" => index + 1, "x" => (bounds["x"] - window["x"]) * scale, "y" => (bounds["y"] - window["y"]) * scale,
          "w" => bounds["width"] * scale, "h" => bounds["height"] * scale }
      end
    end
  end
end
