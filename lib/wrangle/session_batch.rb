# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "securerandom"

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
        # The options of one menu share its node, as do the keys of one field.
        action["kind"] == target["kind"] && action[key] == target[key] &&
          (!%w[select key].include?(target["kind"]) || %w[value key].all? { action[_1] == target[_1] })
      end
      raise ArgumentError, "#{label(target)} matches multiple actions" if matches.size > 1

      matches.first
    end

    def batch_targets(list)
      raise ArgumentError, "Observe before acting" unless @page
      unless list.is_a?(Array) && list.size.between?(1, 32) && list.all?(Hash)
        raise ArgumentError, "Expected a list of 1..32 steps with refs"
      end

      shots = list.filter_map { _1["shot"] }
      raise ArgumentError, "Expected shot: true, false or 'window'" unless shots.all? { [true, "window"].include?(_1) }
      raise ArgumentError, "At most 8 shots per batch" if shots.size > 8

      list.map { |step| chosen(step["ref"]) }.each do |target|
        raise ArgumentError, "Answer what Safari asks by itself, with act" if target["kind"] == "prompt"
      end
    end

    def steps(request)
      before = @page
      list = request["steps"]
      targets = batch_targets(list)
      tiles = []
      entries = []
      targets.each_with_index do |target, index|
        settle = index == targets.size - 1 ? request.fetch("settle", 3) : 0.3
        entry = batch_step(target, list[index], settle) do |kind|
          tiles << batch_tile(target, list[index], index, kind)
          tiles.size - 1
        end
        entries << entry.merge("index" => index)
        break unless entry["ok"]
      end
      error = entries.last["error"]
      describe(before, @page).merge("steps" => entries, "completed" => entries.count { _1["ok"] },
                                    "sheet" => batch_sheet(tiles),
                                    "stopped" => ("step #{entries.size}: #{error}" if error)).compact
    end

    def batch_step(target, step, settle)
      entry = { "executed" => label(target), "kind" => target["kind"] }.merge(step.slice("select_range"))
      raise PromptUp, @page["text"] if @page["prompt"]

      action = matching_action(target)
      raise ArgumentError, "#{label(target)} is no longer on the page" unless action

      result = perform_act(action, step, settle)
      entry.merge!(result.slice("executed", "kind", "retried", "upload"), "ok" => true)
      entry["shot"] = batch_shot { yield(entry["kind"]) } if step["shot"]
      entry.compact
    rescue Wrangle::Error, ArgumentError => e
      entry.merge("ok" => false, "error" => e.message)
    end

    # The step itself was done: when it made Safari ask something, there is just no picture.
    def batch_shot
      yield
    rescue PromptUp
      nil
    end

    def requested_files(step)
      raw = step["files"] || step["file"]
      list = raw.is_a?(Array) ? raw : [raw].compact
      list.empty? ? nil : list
    end

    def batch_tile(target, step, index, kind)
      directory = File.join(File.dirname(@socket_path), "shots")
      FileUtils.mkdir_p(directory)
      path = File.join(directory, "#{SecureRandom.hex(12)}.png")
      shot = screenshot("path" => path, "annotate" => false)
      if step["shot"] == true
        action = matching_action(target)
        raise ArgumentError, "#{label(target)} is no longer on the page" unless action

        ref = @page["actions"].index(action) + 1
        shot = zoom({ "ref" => ref }, path, shot)
      end
      direction = step.fetch("direction", "left") if kind == "drag"
      { path: shot.fetch("path"), label: ["step", index + 1, kind, direction].compact.join(" ") }
    end

    def batch_sheet(tiles)
      return if tiles.empty?
      return tiles.first[:path] if tiles.one?

      output = tiles.first[:path].sub(/\.png\z/, "-sheet.png")
      command = SwiftTool.command(File.expand_path("macos/sheet.swift", __dir__))
      _, error, status = Open3.capture3(*command, output, stdin_data: JSON.generate(tiles))
      raise BridgeError, "Could not assemble the contact sheet: #{error.strip}" unless status.success?

      output
    end
  end
end
