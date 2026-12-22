# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "securerandom"

module Wrangle
  # `wrangle agent-tool act REQUEST [--from N]`, which the agent's extension runs: the batch is checked whole, then
  # carried out one checked step at a time. A risky step stops the call before it runs, with a question written to
  # the run's folder; after a yes the extension calls again from that step, so a step already done never runs twice.
  # Only `wrangle agent` writes the yes, bound to the digest of that one step; the model only ever sets REQUEST.
  class AgentTool
    ASK = 4
    # Not a failure: the user is speaking. Told apart from 0 so no later step runs.
    PAUSED = 6

    def initialize(dir: ENV.fetch("WRANGLE_AGENT_DIR"), shot: ENV.fetch("WRANGLE_AGENT_SHOT"),
                   guard: -> { AgentGuard.new }, mac: ->(args) { Open3.capture3(VncTool.binary, *args) })
      @dir = dir
      @shot = shot
      @guard = guard
      @mac = mac
    end

    def run(request, from = nil)
      pending = take_pending(from)
      index = from || 0
      guard = @guard.call
      plan = guard.checked(request, from: index, selected: pending&.fetch("selected", nil))
      approved = pending && approved?(guard, plan.first, index, pending)
      refuse("the screen changed since you asked; nothing was done") if pending && !approved
      last = index + plan.size
      loop do
        status = step(guard, plan.first, index, approved)
        return status unless status.zero?

        index += 1
        return 0 if index == last

        approved = false
        selected = plan[1].selected
        guard = @guard.call
        plan = guard.checked(request, from: index, selected:)
      end
    rescue AgentGuard::Refused => e
      warn e.message
      2
    end

    private

    # Nonzero stops the call: a question, a pause or a failure. Zero carries on with the next step.
    def step(guard, checked, index, approved)
      return paused(index) if File.exist?(path("hold"))
      return ask(guard, checked, index, checked.asks) if checked.asks.any? && !approved

      batch = ["--batch", JSON.generate([checked.step]), "--shot", @shot]
      out, err, status = @mac.call(guard.look + (approved ? [] : AgentGuard::STRICT) + batch)
      $stdout.print(out)
      return ask(guard, checked, index, [err.strip.sub(/\AAsk: /, "")]) if status.exitstatus == ASK && !approved
      return 0 if status.success?

      warn(err)
      status.exitstatus || 1
    end

    def path(name) = File.join(@dir, name)

    # A question and its yes last for one call only: whatever happens, both are gone afterwards.
    def take_pending(from)
      pending = JSON.parse(File.read(path("pending.json"))) if File.exist?(path("pending.json"))
      pending&.store("yes", File.read(path("approved")).strip) if File.exist?(path("approved"))
      FileUtils.rm_f([path("pending.json"), path("approved")])
      return unless from
      return pending if pending && pending["from"] == from

      refuse("nothing was asked about step #{from + 1}")
    end

    def approved?(guard, step, index, pending)
      digest = guard.digest(step, index, pending["nonce"])
      pending["digest"] == digest && pending["yes"] == digest
    end

    def ask(guard, step, index, reasons)
      question, detail = AgentGuard.question(step, reasons)
      refuse("too long to show the user in full; tell them to do it by hand") unless question
      nonce = SecureRandom.hex(16)
      File.write(path("pending.json"),
                 JSON.generate(from: index, nonce:, digest: guard.digest(step, index, nonce), selected: step.selected,
                               question:, detail:), perm: 0o600)
      ASK
    end

    def paused(index)
      puts "Paused before step #{index + 1}: the user is speaking. That step and the rest were not done; " \
           "follow what they say next."
      PAUSED
    end

    def refuse(reason)
      raise AgentGuard::Refused, "Blocked: #{reason}. Do not try to get around this. Tell the user what to do by hand."
    end
  end
end
