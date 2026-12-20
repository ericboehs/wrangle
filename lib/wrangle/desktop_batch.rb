# frozen_string_literal: true

module Wrangle
  # A whole step sequence in one call, for a caller that already knows the steps (the agent driving
  # Wrangle is the planner). Each step names its control the way an observation shows it (role and
  # label, matched case-insensitively against the window as it is at that moment, never a stale ref;
  # only the first step may give a ref from the caller's last look) and goes through the same preview,
  # policy and verified execute as one act. The batch stops at the first step that does not match
  # exactly one candidate offering that operation, is not delivered, or needs approval the caller did
  # not give (approve_operations names the operations the user approved for this batch).
  module DesktopBatch
    MAX_BATCH = 16

    private

    def steps(request)
      @batch_last = nil
      ensure_usable!
      list = Array(request["steps"])
      raise ArgumentError, "steps needs 1-#{MAX_BATCH} steps" unless list.length.between?(1, MAX_BATCH)

      approved = Array(request["approve_operations"]).map(&:to_s)
      done = []
      list.each_with_index do |raw, index|
        stop = batch_step(raw.to_h.transform_keys(&:to_s), index, approved, done)
        return stop if stop
      end
      batch_reply(done, @batch_last, nil, nil)
    end

    # nil to carry on, or the reply to stop with.
    def batch_step(item, index, approved, done)
      number = batch_ref(item, index)
      unless number
        reason = "no unique #{item["operation"]} on #{item["role"]} #{item["label"].inspect}"
        return batch_reply(done, @batch_last, index, reason)
      end

      if @batch_last && @batch_last.dig("receipt", "effect") != "verified" &&
         @policy.requires_verified_focus?(scope: @scope, candidate: current.fetch("candidates").fetch(number - 1),
                                          operation: item["operation"])
        return batch_reply(done, @batch_last, index, "previous effect not verified")
      end

      @batch_last = step("ref" => number, "operation" => item["operation"], "text" => item["text"],
                         "approve_operations" => approved)
      done << { "index" => index, "operation" => item["operation"], "label" => item["label"],
                "status" => @batch_last["status"] }
      batch_reply(done, @batch_last, index, @batch_last["status"]) unless @batch_last["status"] == "delivered"
    end

    def batch_ref(item, index)
      return item["ref"] if index.zero? && item["ref"].is_a?(Integer)

      candidates = current.fetch("candidates")
      matches = candidates.each_index.select { |position| batch_fits?(item, candidates[position]) }
      matches.one? ? matches.first + 1 : nil
    end

    def batch_fits?(item, candidate)
      candidate["role"].to_s.casecmp?(item["role"].to_s) &&
        candidate["label"].to_s.strip.casecmp?(item["label"].to_s.strip) &&
        Array(candidate["operations"]).include?(item["operation"].to_s)
    end

    def batch_reply(done, last, stopped_at, reason)
      @batch_last = nil
      base = last&.except("receipt", "proposal") || compact(current, nil)
      base.merge("status" => stopped_at ? "stopped" : "completed", "steps" => done,
                 "stopped_at" => stopped_at, "reason" => reason, "proposal" => last&.dig("proposal")).compact
    end
  end
end
