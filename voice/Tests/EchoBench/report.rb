# frozen_string_literal: true

require 'json'

# Inputs: the calibration and held-out Swift test logs, in that order.
def rows(path)
  File.foreach(path).filter_map.with_index do |line, index|
    next unless line.start_with?('ECHO ')

    JSON.parse(line.delete_prefix('ECHO '))
  rescue JSON::ParserError
    abort "Incomplete benchmark output at #{path}:#{index + 1}"
  end
end

def words(text)
  text.downcase.scan(/[[:alpha:]]+/)
end

def errors(source, heard)
  row = (0..source.size).to_a
  heard.each do |word|
    next_row = [row.first + 1]
    source.each_with_index do |token, i|
      next_row << [row[i + 1] + 1, next_row[i] + 1, row[i] + (token == word ? 0 : 1)].min
    end
    row = next_row
  end
  row.last
end

return unless $PROGRAM_NAME == __FILE__

calibration = rows(ARGV.fetch(0)).group_by { |row| row[2] }
test = rows(ARGV.fetch(1)).group_by { |row| row[2] }
abort 'No results' if test.empty?
test.each do |filter, trials|
  tune = calibration.fetch(filter)
  abort "Incomplete results for #{filter}" unless tune.size == 38 && trials.size == 282
  # Prefer safety: half the smallest observed user-trial residual fraction,
  # capped at 10%. Never optimize on test results. No text enters the decision.
  user_scores = tune.flat_map { |_, _, _, expected, *_, sentences| expected.empty? ? [] : sentences.map(&:last) }
  threshold = [0.10, (user_scores.min || 0) / 2.0].min
  puts "#{filter} tune=#{tune.size} test=#{trials.size} threshold=#{threshold}"
  [0, threshold].uniq.each do |cutoff|
    next if filter == 'raw' && cutoff.positive?
    totals = Hash.new { |h, k| h[k] = Hash.new(0) }
    seconds = audio = cpu = extra = 0.0
    trials.each do |i, name, _, expected, samples, scored, dsp, check, sentences|
      seconds += samples / 16_000.0
      audio += scored / 16_000.0
      cpu += dsp
      extra += check if cutoff.positive?
      kept = sentences.reject { |_, score| score < cutoff }
      heard = words(kept.map(&:first).join(' '))
      source = words(expected)
      groups = [name]
      groups << 'allTalk' unless source.empty?
      groups << 'newTalk' if %w[quiet equal loud stop].include?(name)
      groups.each do |group|
        t = totals[group]
        t[:n] += 1
        if source.empty?
          t[:false] += kept.size
        else
          t[:words] += source.size
          t[:errors] += errors(source, heard)
          t[:lost] += 1 if (source & heard).empty?
          t[:removed] += sentences.size - kept.size
          original = words(sentences.map(&:first).join(' '))
          t[:new_loss] += 1 if (source & heard).empty? && !(source & original).empty?
          t[:worse] += 1 if errors(source, heard) > errors(source, original)
        end
      end
    end
    puts format('  cutoff=%.5f CPU=%.3f%% (DSP %.3f%%)', cutoff, 100 * (cpu / seconds + extra / audio), 100 * cpu / seconds)
    totals.each { |name, counts| puts "    #{name}: #{counts}" }
  end
end
