# frozen_string_literal: true

# A game-only runner for The Password Game (neal.fun/password-game), VM only.
# VM Safari needs 'Allow JavaScript from Apple Events'; zoom/scroll change via Apple Events JS outside Wrangle.
#
# Eric approved this runner, for this game only, in the Tart VM: a planner model writes the whole
# password and Wrangle types it into the game's password box. It is not general planner-written text.
# Each round it reads the rules (page text plus a screenshot for the visual ones: CAPTCHA, map,
# chess, colour), asks the model for a password that satisfies every rule at once, sets it, and
# repeats until the highest rule stops rising. The model runs on the host; no key enters the VM.
#
#   ruby bench/password_game.rb [--model gpt-6.3-astra] [--effort medium] [--minutes 20] [--stall 5]
require "date"
require "json"
require "net/http"
require "open3"
require "optparse"
require "time"

module PasswordGame
  ROOT = File.expand_path("..", __dir__)
  VM = ENV.fetch("WRANGLE_VM", "wrangle-bench")
  URL = "https://neal.fun/password-game/"
  SESSION = "pg"

  module_function

  def wrangle(*)
    out, status = Open3.capture2e("ruby", File.join(ROOT, "bench", "vm-wrangle"), *, chdir: ROOT)
    [out, status.exitstatus]
  end

  def guest(*command)
    out, status = Open3.capture2e("tart", "exec", VM, *command)
    [out, status.exitstatus]
  end

  def rules(text)
    text.scan(/^Rule (\d+)\n(.+?)(?=\nRule \d+\n|\z)/m).map { |n, body| [n.to_i, body.strip] }.sort
  end

  # The game box is the only textbox the page offers; its ref can change as rules appear.
  # Observe lists only what is on screen, and the shot scrolled the failing rule to the top.
  # The screenshot zoom (FRAME) breaks Wrangle's hit-test, so acting happens at the page's own zoom.
  SHOW_BOX = 'document.documentElement.style.zoom = ""; ' \
             'document.querySelector(".ProseMirror, [contenteditable]")?.scrollIntoView({block: "center"})'

  def show_box
    guest("osascript", "-e",
          "tell application \"Safari\" to do JavaScript #{SHOW_BOX.to_json} in current tab of front window")
  end

  def actions(*command)
    out, status = wrangle(*command, "--session", SESSION, "--json")
    return [] unless status.zero?

    JSON.parse(out).dig("value", "actions") || []
  rescue JSON::ParserError
    []
  end

  def box_ref(list)
    list.find { _1["role"] == "textbox" && _1["kind"] == "fill" }&.fetch("ref")
  end

  def bold_ref(list)
    list.find { _1["kind"] == "click" && _1["label"].to_s.match?(/\bbold\b/i) }&.fetch("ref")
  end

  # Each vowel run: put the box back on screen, observe, select the run, click the game's Bold button.
  # Rules reflow the page between steps, so every pair starts from a fresh observation.
  # Character offsets (code points) of vowels in the box that are not inside <strong> or <b>.
  PLAIN_VOWELS = "(function () { var box = document.querySelector('.ProseMirror, [contenteditable]'); " \
                 "if (!box) return '[]'; var out = [], i = 0, w = document.createTreeWalker(box, 4); " \
                 "for (var n = w.nextNode(); n; n = w.nextNode()) { var bold = n.parentElement.closest('strong, b'); " \
                 "Array.from(n.data).forEach(function (c) { if (/[aeiou]/i.test(c) && !bold) out.push(i); i++; }); } " \
                 "return JSON.stringify(out); })()"

  def plain_vowels
    out, = guest("osascript", "-e",
                 "tell application \"Safari\" to do JavaScript #{PLAIN_VOWELS.to_json} in current tab of front window")
    JSON.parse(out)
  rescue JSON::ParserError
    []
  end

  def runs(offsets) = offsets.slice_when { |a, b| b != a + 1 }.map { [_1.first, _1.last + 1] }

  def bold_vowels(password)
    ranges = password.to_enum(:scan, /[aeiou]+/i).map { Regexp.last_match.offset(0) }
    3.times do
      bold_ranges(ranges)
      ranges = runs(plain_vowels)
      break if ranges.empty?
    end
  end

  def bold_ranges(ranges)
    ranges.each do |from, to|
      show_box
      list = actions("observe")
      box = box_ref(list)
      button = bold_ref(list)
      return warn("bold: no box or Bold button on screen") unless box && button

      after = actions("act", box.to_s, "--select-range", "#{from}:#{to}")
      return warn("bold: selecting #{from}:#{to} failed") if after.empty?

      actions("act", (bold_ref(after) || button).to_s)
    end
  end

  # The page renders large, so the newest rules (just under the box, CAPTCHA included) fall below
  # the fold. Widen the window, zoom the page out and put the box at the top before each shot.
  # The first failing rule (".rule-error", newest first) goes at the top of the window, whole.
  FRAME = 'document.documentElement.style.zoom = "0.5"; ' \
          'var miss = document.querySelector(".rule-error"); ' \
          'var box = document.querySelector(".ProseMirror, [contenteditable]"); ' \
          "var target = miss || box; " \
          'if (target) { target.scrollIntoView({block: "start"}); window.scrollBy(0, -10); }'

  def frame
    guest("osascript", "-e", 'tell application "Safari" to set bounds of front window to {0, 25, 1920, 1200}')
    script = "tell application \"Safari\" to do JavaScript #{FRAME.to_json} in current tab of front window"
    guest("osascript", "-e", script)
    sleep 0.3
  end

  def screenshot
    frame
    guest("screencapture", "-x", "/tmp/pg-round.png")
    guest("sips", "-Z", "1600", "/tmp/pg-round.png", "--out", "/tmp/pg-round-s.png")
    png, = Open3.capture2("tart", "exec", VM, "cat", "/tmp/pg-round-s.png", binmode: true)
    png
  end

  # Facts the page cannot give the model: the guest's date, today's Wordle answer, the moon phase.
  def facts
    day = Date.parse(guest("date", "+%Y-%m-%d").first.strip)
    wordle = begin
      JSON.parse(Net::HTTP.get(URI("https://www.nytimes.com/svc/wordle/v2/#{day.iso8601}.json")))["solution"]
    rescue StandardError
      nil
    end
    { "date" => day.iso8601, "wordle_answer" => wordle, "moon_phase_emoji" => moon(day) }
  end

  def moon(day)
    age = (day.jd - Date.new(2000, 1, 6).jd) % 29.530588853
    %w[🌑 🌒 🌓 🌔 🌕 🌖 🌗 🌘][((age / 29.530588853 * 8) + 0.5).floor % 8]
  end

  def ask(model, effort, password, rules, facts, png)
    prompt = <<~PROMPT
      You are playing The Password Game. Write ONE password that satisfies EVERY rule below at the
      same time (old rules still apply). Check digit sums, Roman numeral products, element
      symbols and every other constraint carefully before answering. Read visual rules (CAPTCHA,
      map, chess, colour) from the screenshot. Keep the password as short as the rules allow,
      and keep anything the rules say to protect (for example an egg or a chicken).
      Facts you may need: #{facts.to_json}
      Current password: #{password.inspect}
      Rules:
      #{rules.map { |n, body| "Rule #{n}: #{body}" }.join("\n")}
      Set bold_vowels to true when the rules require bold vowels. The runner applies the formatting.
      Reply with JSON only: {"password": "...", "bold_vowels": false, "notes": "one line on anything you could not satisfy"}
    PROMPT
    body = {
      "model" => model, "reasoning" => { "effort" => effort },
      "input" => [{ "role" => "user", "content" => [
        { "type" => "input_text", "text" => prompt },
        { "type" => "input_image", "image_url" => "data:image/png;base64,#{[png].pack("m0")}" }
      ] }]
    }
    uri = URI("https://api.openai.com/v1/responses")
    request = Net::HTTP::Post.new(uri, "Authorization" => "Bearer #{ENV.fetch("OPENAI_API_KEY")}",
                                       "Content-Type" => "application/json")
    request.body = body.to_json
    reply = Net::HTTP.start(uri.host, uri.port, use_ssl: true, read_timeout: 180) { _1.request(request) }
    raise "HTTP #{reply.code}" unless reply.is_a?(Net::HTTPSuccess)

    text = JSON.parse(reply.body)["output"].flat_map { Array(_1["content"]) }
                                           .filter_map { _1["text"] }.join
    JSON.parse(text[/\{.*\}/m])
  end

  def run(model:, effort:, minutes:, stall:)
    guest("osascript", "-e", 'tell application "Safari" to activate')
    wrangle("close", "--session", SESSION)
    wrangle("open", URL, "--session", SESSION)
    sleep 2
    log_path = File.join(ROOT, "bench", "results", "password-game-#{Time.now.strftime("%Y%m%d-%H%M%S")}.jsonl")
    deadline = Time.now + (minutes * 60)
    password = ""
    best = 0
    flat = 0
    known = facts
    round = 0
    while Time.now < deadline && flat < stall
      round += 1
      text, = wrangle("text", "--session", SESSION)
      seen = rules(text)
      started = Time.now
      answer = begin
        ask(model, effort, password, seen, known, screenshot)
      rescue StandardError => e
        { "password" => password, "notes" => "model error: #{e.message[0, 160]}" }
      end
      password = answer["password"].to_s.gsub(/[\u0000-\u001f\u007f]/, "")
      show_box
      ref = box_ref(actions("observe"))
      typed = ref && !password.empty? ? wrangle("act", ref.to_s, "--text", password, "--session", SESSION).last : nil
      bold_vowels(password) if typed&.zero? && answer["bold_vowels"] == true
      sleep 1.5
      reached = rules(wrangle("text", "--session", SESSION).first).map(&:first).max.to_i
      flat = reached > best ? 0 : flat + 1
      best = [best, reached].max
      entry = { "round" => round, "rule" => reached, "best" => best, "seconds" => (Time.now - started).round(1),
                "typed" => typed, "password" => password, "notes" => answer["notes"] }
      File.open(log_path, "a") { _1.puts(entry.to_json) }
      puts format("round %<round>2d  rule %<rule>2d  best %<best>2d  %<seconds>5.1fs  %<notes>s",
                  round:, rule: reached, best:, seconds: entry["seconds"], notes: answer["notes"].to_s[0, 90])
    end
    puts "best rule #{best} in #{round} rounds (#{model}:#{effort}); log #{log_path}"
    best
  end
end

if $PROGRAM_NAME == __FILE__
  options = { model: "gpt-6.3-astra", effort: "medium", minutes: 20, stall: 5 }
  OptionParser.new do |parser|
    parser.on("--model M") { options[:model] = _1 }
    parser.on("--effort E") { options[:effort] = _1 }
    parser.on("--minutes N", Float) { options[:minutes] = _1 }
    parser.on("--stall N", Integer, "stop after N rounds without a new rule") { options[:stall] = _1 }
  end.parse!
  PasswordGame.run(**options)
end
