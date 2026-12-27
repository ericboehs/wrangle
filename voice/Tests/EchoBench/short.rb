# frozen_string_literal: true

require "json"

rows = Hash.new { |hash, key| hash[key] = [] }
held = nil
ARGF.each_line do |line|
  held = line.split.last if line.start_with?("HELD ")
  next unless line.start_with?("SHORT ")

  index, name, path, expected, heard = JSON.parse(line.delete_prefix("SHORT "))
  texts = heard.filter_map { |text, keep, _votes| text.downcase.scan(/[a-z]+/).join(" ") if keep }.reject(&:empty?)
  key = expected.empty? ? "set#{held}-#{name}" : "#{name}-#{path}"
  rows[key] << [index, texts.size, texts.include?(expected)]
end
abort "incomplete table" unless rows.size == 28
failed = []
rows.sort.each do |key, trials|
  held = key.start_with?("set")
  abort "incomplete #{key}" unless trials.map(&:first).sort == (0...(held ? 20 : 24)).to_a
  if held
    count = trials.sum { _1[1] }
    puts "#{key}: #{count} false sentences"
    failed << key if count > (key.end_with?("cold") ? 1 : 0)
  else
    exact = trials.count(&:last)
    puts "#{key}: #{trials.count { _1[1].positive? }} kept, #{exact} exact"
    failed << key if key.end_with?("-split") && exact < rows.fetch(key.sub(/-split$/, "-raw")).count(&:last)
  end
end
abort "regressions: #{failed.join(', ')}" unless failed.empty?
