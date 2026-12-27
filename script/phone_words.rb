# frozen_string_literal: true

# No transcript, examples or exception details leave this process.
require_relative "../lib/wrangle"

counts = Hash.new(0)
begin
  File.foreach(File.expand_path("~/.wrangle/logs/voice-trace.log"), encoding: "UTF-8") do |line|
    text = line.scrub[/\bheard "(.*?)"(?: \(begun .*?\))? -> /, 1] or next
    device = Wrangle::DeviceRequest.read(text)&.device
    counts[device] += 1
  end
rescue StandardError
  abort "Could not count voice requests."
end
puts "total: #{counts.values.sum}", "phone: #{counts[:mini]}", "say iPhone mini: #{counts[:ambiguous]}",
     "Mac: #{counts[nil] + counts[:mac]}"
puts "other device: #{counts[:other]}" if counts[:other].positive?
