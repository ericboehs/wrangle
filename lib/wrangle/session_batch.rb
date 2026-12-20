# frozen_string_literal: true

module Wrangle
  # Refs belong to one observation. Bind them all before delivery, then follow controls, not numbers.
  module SessionBatch
    private

    def act(request)
      raise ArgumentError, "Observe before acting" unless @page

      before = @page
      result = perform_act(chosen(request["ref"]), request, request.fetch("settle", 3), request["expect"])
      describe(before, @page).merge(result)
    end

    def chosen(ref)
      available = @page["actions"]
      unless ref.is_a?(Integer) && ref.positive? && ref <= available.size
        raise ArgumentError, "No action ##{ref.inspect} in the last observation; it offered #{available.size}"
      end

      available[ref - 1]
    end

    def matching_action(target)
      key = target["node"] ? "node" : "label"
      matches = @page["actions"].select do |action|
        action["kind"] == target["kind"] && action[key] == target[key]
      end
      raise ArgumentError, "#{label(target)} matches multiple actions" if matches.size > 1

      matches.first
    end

    def batch_targets(list)
      raise ArgumentError, "Observe before acting" unless @page
      unless list.is_a?(Array) && list.size.between?(1, 32) && list.all?(Hash)
        raise ArgumentError, "Expected a list of 1..32 steps with refs"
      end

      list.map { |step| chosen(step["ref"]) }
    end

    def steps(request)
      before = @page
      list = request["steps"]
      targets = batch_targets(list)
      entries = []
      targets.each_with_index do |target, index|
        settle = index == targets.size - 1 ? request.fetch("settle", 3) : 0.3
        entry = batch_step(target, list[index], settle)
        entries << entry.merge("index" => index)
        break unless entry["ok"]
      end
      error = entries.last["error"]
      describe(before, @page).merge("steps" => entries, "completed" => entries.count { _1["ok"] },
                                    "stopped" => ("step #{entries.size}: #{error}" if error)).compact
    end

    def batch_step(target, step, settle)
      entry = { "executed" => label(target), "kind" => target["kind"] }.merge(step.slice("select_range"))
      action = matching_action(target)
      raise ArgumentError, "#{label(target)} is no longer on the page" unless action

      result = perform_act(action, step, settle)
      entry.merge(result.slice("executed", "kind", "retried"), "ok" => true)
    rescue Wrangle::Error, ArgumentError => e
      entry.merge("ok" => false, "error" => e.message)
    end
  end
end
