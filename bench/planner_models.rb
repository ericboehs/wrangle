# frozen_string_literal: true

# Replays one recorded plan_steps request (bench/planner/*.json) against several planner models and
# reasoning efforts, N times each, and scores latency and whether the predicted steps are right.
#
#   ruby bench/planner_models.rb [N]
require "json"
require "net/http"

N = Integer(ARGV.fetch(0, "3"))
REQUEST = JSON.parse(File.read(File.join(__dir__, "planner", "finder-rename-plan-steps.json")))
# [model, effort, service tier]; "fast" is OpenAI's Fast mode (ex-Priority, 2x token price).
VARIANTS = ENV.fetch("PLANNER_VARIANTS", "gpt-6-luna:low gpt-6-luna:low:fast gpt-6-luna:minimal:fast " \
                                         "gpt-6.1-terra:low gpt-6.1-terra:low:fast gpt-6.3-astra:low " \
                                         "gpt-6.3-astra:low:fast").split.map { |spec| spec.split(":") }.freeze

# The sequence that renames the file: select it, Return, type the new name, Return.
def correct?(steps)
  ops = steps.map { _1["operation"] }
  return false unless ops == %w[SELECT KEY_RETURN SET_TEXT KEY_RETURN]

  steps[0]["label"].casecmp?("draft.txt") && steps[2]["label"].casecmp?("In-place editor") &&
    steps[2]["text_index"].is_a?(Integer) && steps[3]["label"].casecmp?("In-place editor")
end

def call(model, effort, tier = nil)
  body = REQUEST.merge("model" => model)
  body["reasoning"] = { "effort" => effort } if effort
  body["service_tier"] = tier if tier
  uri = URI("https://api.openai.com/v1/responses")
  request = Net::HTTP::Post.new(uri, "Authorization" => "Bearer #{ENV.fetch("OPENAI_API_KEY")}",
                                     "Content-Type" => "application/json")
  request.body = JSON.generate(body)
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, read_timeout: 120) { _1.request(request) }
  seconds = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
  return [seconds, nil, "HTTP #{response.code}: #{response.body[0, 120]}"] unless response.code == "200"

  reply = JSON.parse(response.body)
  text = reply["output"].flat_map { Array(_1["content"]) }.find { _1["type"] == "output_text" }&.fetch("text")
  steps = JSON.parse(text.to_s)["steps"] || []
  [seconds, correct?(steps), steps.map { "#{_1["operation"]}:#{_1["label"]}" }.join(" > ")]
rescue StandardError => e
  [0, nil, "#{e.class}: #{e.message[0, 80]}"]
end

rows = VARIANTS.map do |model, effort, tier|
  Thread.new do
    runs = Array.new(N) { call(model, effort, tier) }
    ok = runs.count { _1[1] == true }
    times = runs.map(&:first).select(&:positive?)
    median = times.sort[times.length / 2]
    { "planner" => [model, effort, tier].compact.join(":"), "correct" => "#{ok}/#{N}",
      "median_s" => median&.round(2), "min_s" => times.min&.round(2), "sample" => runs.first[2][0, 140] }
  end
end.map(&:value)
puts JSON.pretty_generate(rows)
File.write(File.join(__dir__, "results", "planner-models.json"), JSON.pretty_generate(rows))
