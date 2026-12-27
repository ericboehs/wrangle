# frozen_string_literal: true

# Usage: split.rb tune.log | split.rb previous-test.log split-test.log | split.rb second.log
require_relative 'report'

trials = ARGV.flat_map { |path| rows(path) }.group_by { |r| r[2] }
counts = trials.fetch('split').size
abort 'Incomplete set' unless [78, 282, 200].include?(counts)
paths = counts == 78 ? ['split'] : %w[raw aec3 split]
threshold = 16
paths.each do |path|
  group = trials.fetch(path)
  keys = group.map { |i, name, _, prompt, *| [name, i, prompt] }
  abort 'Unpaired or duplicate trials' unless keys.uniq.size == counts && keys.sort == trials['split'].map { |i, name, _, prompt, *| [name, i, prompt] }.sort
  cpu = group.sum { |r| r[6] } / group.sum { |r| r[4] }
  cpu += group.sum { |r| r[7] } / group.sum { |r| r[5] } if path == 'split'
  puts format('%s CPU %.3f%%', path, cpu * 1_600_000)
  group.group_by { |r| r[1] }.each do |name, cases|
    false_count = lost = edits = tokens = 0
    cases.each do |index, _, _, expected, *_, sentences|
      kept = path == 'split' ? sentences.select { |_, votes| votes >= threshold } : sentences
      source = words(expected)
      heard = words(kept.map(&:first).join(' '))
      if source.empty?
        false_count += kept.size
      else
        edits += errors(source, heard)
        tokens += source.size
        lost += 1 if (source & heard).empty?
      end
      puts "  #{index} #{expected}: #{sentences.inspect}" if counts == 78
    end
    score = tokens.zero? ? "#{false_count} false" : "#{edits}/#{tokens} edits #{lost} lost"
    puts "#{name} (#{cases.size}) #{score}"
  end
end
