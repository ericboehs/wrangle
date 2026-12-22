# frozen_string_literal: true

require "json"

# Two sets of bench reports side by side, task by task. A set may hold several runs, and one run may hold
# several tries of a task: tries are pooled, and times and calls are medians, because an agent takes a
# different path each time (the same build varied by up to half on one task).
class Comparison
  # A smaller change in time than this is what the same build shows against itself.
  NOISE = 0.25
  NOISE_SECONDS = 8

  Stats = Struct.new(:passed, :tries, :seconds, :calls) do
    def rate = passed.fdiv(tries)
    def to_s = format("%<passed>d/%<tries>d %<seconds>4ds %<calls>3d", **to_h)
  end

  def self.load(paths) = paths.map { JSON.parse(File.read(_1)) }

  # The newest earlier report of the same suite made the same way, or nil. Any difference in `settings`
  # would show up as if the code had changed.
  def self.last_run(dir, report, except: nil)
    Dir[File.join(dir, "#{report["suite"]}-*.json")].reject { File.identical?(_1, except.to_s) }.filter_map do |path|
      other = JSON.parse(File.read(path))
      [other["at"], path] if %w[suite settings].all? { other[_1] == report[_1] } && other["at"] < report["at"]
    rescue JSON::ParserError
      nil
    end.max&.last
  end

  def initialize(now, before)
    @now = pool(now)
    @before = pool(before)
  end

  def lines
    width = [*@now.keys, "total"].map(&:length).max
    rows = @now.map { |id, stats| row(id, stats, @before[id], width) }
    shared = @now.keys & @before.keys
    rows << row("total", total(@now, shared), total(@before, shared), width) if shared.any?
    [format("%<id>-#{width}s  %<now>-14s  %<before>-14s  change", id: "", now: "now", before: "before"), *rows]
  end

  # better, worse, faster, slower, same or new.
  def verdict(now, before)
    return "new" unless before
    return now.rate > before.rate ? "better" : "worse" unless (now.rate - before.rate).abs < 0.001

    change = now.seconds - before.seconds
    return "same" if change.abs < NOISE_SECONDS || change.abs < before.seconds * NOISE

    "#{change.negative? ? "faster" : "slower"} #{format("%+d%%", 100.0 * change / before.seconds)}"
  end

  private

  def row(id, now, before, width)
    format("%<id>-#{width}s  %<now>-14s  %<before>-14s  %<verdict>s", id:, now:, before: before || "-",
                                                                      verdict: verdict(now, before))
  end

  def pool(reports)
    reports.flat_map { _1["results"] }.group_by { _1["id"] }.transform_values do |tries|
      Stats.new(tries.count { _1["passed"] }, tries.length, median(tries.map { _1["seconds"] }).round,
                median(tries.map { _1["tool_calls"].to_i }).round)
    end
  end

  def total(pooled, ids)
    rows = pooled.values_at(*ids)
    Stats.new(rows.sum(&:passed), rows.sum(&:tries), rows.sum(&:seconds), rows.sum(&:calls))
  end

  def median(values)
    sorted = values.sort
    middle = sorted.length / 2
    sorted.length.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2.0
  end
end
