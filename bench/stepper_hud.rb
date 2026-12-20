# frozen_string_literal: true

require "json"
require "open3"

# The on-screen panel for a recorded stepper run: it reads pi's JSON event stream as it arrives and
# shows the model, elapsed time, tool calls and what the agent is doing in the guest overlay's `hud`
# line. It never touches the page: the rule reached comes from the agent's own tool results.
class StepperHud
  # Writes one overlay line without blocking: the FIFO is opened non-blocking, so with no overlay
  # reading it the open fails and the line is dropped (a plain redirect would wait forever).
  NONBLOCKING_WRITE = <<~'SH'.chomp
    f="$(getconf DARWIN_USER_TEMP_DIR)wrangle-overlay.fifo"; [ -p "$f" ] && [ ! -L "$f" ] && perl -MFcntl -e 'sysopen(my $fh, $ARGV[0], O_WRONLY|O_NONBLOCK|O_NOFOLLOW) or exit 0; syswrite($fh, "$ARGV[1]\n")' "$f" "$1"
  SH

  def initialize(machine:, task:, model:, notes: [])
    @vm = machine
    @task = task
    @model = model
    @notes = notes
    @started = Time.now
    @calls = Hash.new(0)
    @rule = 0
    @now = "starting"
    @dirty = true
    @running = true
    @writer = Thread.new { write_loop }
  end

  # One line of pi's --mode json output.
  def line(text)
    event = JSON.parse(text)
    return unless event["type"] == "message_end"

    message = event["message"] || {}
    content = message["content"].is_a?(Array) ? message["content"] : []
    message["role"] == "assistant" ? tool_calls(content) : results(content)
  rescue JSON::ParserError
    nil
  end

  def finish(summary)
    @now = summary
    @dirty = true
    @running = false
    @writer.join(5)
  end

  private

  def tool_calls(content)
    content.each do |part|
      next unless part["type"] == "toolCall"

      args = part["arguments"] || {}
      @calls[:all] += 1
      @calls[:shots] += 1 if args["action"] == "screenshot"
      @calls[:lookups] += 1 if args["action"] == "open" && (args["tab_of"] || args["session"].to_s =~ /lookup/)
      @now = describe(part["name"], args)
      @dirty = true
    end
  end

  def results(content)
    text = content.filter_map { _1["text"] }.join(" ")
    rule = text.scan(/\bRule (\d+)\b/).flatten.map(&:to_i).max.to_i
    return unless rule > @rule

    @rule = rule
    @dirty = true
  end

  def describe(tool, args)
    action = args["action"].to_s
    detail = if args["url"] then " #{args["url"].sub(%r{\Ahttps?://(www\.)?}, "")[0, 48]}"
             elsif args["text"] then " \"#{args["text"].to_s[0, 40]}\""
             elsif args["ref"] then " ##{args["ref"]}"
             else ""
             end
    where = if args["tab_of"] then " (lookup tab)"
            elsif args["session"] then " (#{args["session"]})"
            else ""
            end
    "#{tool} #{action}#{detail}#{where}".strip
  end

  def lines
    elapsed = (Time.now - @started).round
    [
      "Wrangle × #{@task}",
      @model.sub(%r{\A[^/]+/}, "").sub(%r{\A[^/]+/}, ""),
      "pi · safari + desktop tools · goal only",
      format("rule %<rule>d   %<m>d:%<s>02d", rule: @rule, m: elapsed / 60, s: elapsed % 60),
      "#{@calls[:all]} calls · #{@calls[:shots]} shots · #{@calls[:lookups]} lookups",
      "now: #{@now}",
      *@notes
    ]
  end

  # One guest write at a time, always the latest state, at most every half second; the clock line
  # ticks once a second even when nothing else changed.
  def write_loop
    last = Time.at(0)
    loop do
      if @dirty || Time.now - last >= 1
        @dirty = false
        last = Time.now
        send_hud(lines.join(" || "))
      end
      break unless @running

      sleep 0.5
    end
    send_hud(lines.join(" || "))
  end

  def send_hud(text)
    Open3.capture2e("tart", "exec", @vm, "bash", "-c",
                    NONBLOCKING_WRITE, "_", "hud #{text.tr("\n", " ")}")
  rescue StandardError
    nil
  end
end
