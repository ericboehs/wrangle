# frozen_string_literal: true

require "json"
require "open3"

require_relative "rule_clock"

# The on-screen panel for a recorded stepper run: it reads pi's JSON event stream as it arrives and
# shows the model, elapsed time, tool calls and what the agent is doing in the guest overlay's `hud`
# line. It never touches the page: the rule reached comes from the agent's own tool results.
class StepperHud
  # Writes one overlay line without blocking: the FIFO is opened non-blocking, so with no overlay
  # reading it the open fails and the line is dropped (a plain redirect would wait forever).
  NONBLOCKING_WRITE = <<~'SH'.chomp
    f="$(getconf DARWIN_USER_TEMP_DIR)wrangle-overlay.fifo"; [ -p "$f" ] && [ ! -L "$f" ] && perl -MFcntl -e 'sysopen(my $fh, $ARGV[0], O_WRONLY|O_NONBLOCK|O_NOFOLLOW) or exit 0; syswrite($fh, "$ARGV[1]\n")' "$f" "$1"
  SH

  PROVIDERS = { "baseten" => "Baseten", "openai" => "OpenAI", "openai-codex" => "OpenAI (Codex)",
                "anthropic" => "Anthropic", "opencode-go" => "OpenCode Go", "fireworks-nexus" => "Fireworks",
                "github-copilot" => "GitHub Copilot", "xai" => "xAI" }.freeze

  DEFAULT_AGENT = "pi · safari + desktop + youtube tools"

  def initialize(machine:, task:, model:, notes: [], clock: nil, attempt: nil, total: nil, agent: DEFAULT_AGENT)
    @agent = agent
    @attempt = "attempt\t#{attempt} of #{total}" if attempt
    @vm = machine
    @clock = clock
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
    message["role"] == "assistant" ? tool_calls(content) : results(message)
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
      @calls[:lookups] += 1 if lookup?(part["name"], args)
      @now = describe(part["name"], args)
      @dirty = true
    end
  end

  # A lookup opens its own window: a safari lookup session, or a new Safari window over VNC (cmd+n).
  def lookup?(tool, args)
    return args["action"] == "key" && args["key"].to_s.downcase == "cmd+n" if tool == "vnc"

    args["action"] == "open" && (args["tab_of"] || args["session"].to_s =~ /lookup/) ? true : false
  end

  def results(message)
    rule = RuleClock.rule_in(message)
    return unless rule > @rule

    @rule = rule
    @dirty = true
  end

  def describe(tool, args)
    action = args["action"].to_s
    action = "youtube #{action}" if tool == "youtube"
    detail = if args["url"] then " #{args["url"].sub(%r{\Ahttps?://(www\.)?}, "")[0, 48]}"
             elsif args["query"] then " #{args["query"].to_s[0, 40].inspect}"
             elsif args["text"] then " \"#{args["text"].to_s[0, 40]}\""
             elsif args["ref"] then " ##{args["ref"]}"
             else ""
             end
    where = if args["tab_of"] then " (lookup tab)"
            elsif args["session"] then " (#{args["session"]})"
            else ""
            end
    "#{action}#{detail}#{where}".strip
  end

  # The model id as provider and a readable name: "baseten/deepseek-ai/DeepSeek-V4.1-Flash-1214-Fast"
  # is Baseten and "DeepSeek V4.1 Flash 1214 Fast".
  def model_parts
    provider, *rest = @model.split("/")
    [PROVIDERS.fetch(provider, provider), rest.last.to_s.tr("-_", "  ")]
  end

  def lines
    elapsed = (Time.now - @started).round
    provider, name = model_parts
    [
      "Wrangle × #{@task}",
      "## Model",
      "provider\t#{provider}",
      "model\t#{name}",
      "agent\t#{@agent}",
      "## Run",
      *Array(@attempt),
      "rule\t#{@rule}#{rule_time}",
      format("time\t%<m>d:%<s>02d", m: elapsed / 60, s: elapsed % 60),
      "calls\t#{@calls[:all]} · #{@calls[:shots]} shots · #{@calls[:lookups]} lookups",
      "## Now",
      @now.length > 90 ? "#{@now[0, 89]}…" : @now,
      *@notes.map { "~ #{_1}" }
    ]
  end

  # How long the current rule has taken, against its limit when the task sets one.
  def rule_time
    return "" unless @clock

    spent = @clock.elapsed.round
    shown = format("%<m>d:%<s>02d", m: spent / 60, s: spent % 60)
    @clock.limit ? " · #{shown} of #{@clock.limit / 60}:00" : " · #{shown}"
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
