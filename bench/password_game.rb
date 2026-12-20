# frozen_string_literal: true

# A game-only runner for The Password Game (neal.fun/password-game), VM only.
# VM Safari needs 'Allow JavaScript from Apple Events'; the runner scrolls and reads the page through Apple
# Events JS outside Wrangle, and never changes the page's zoom. Rule 14 (Street View) is panned with real
# mouse drags from bench/drag.swift, compiled once inside the VM.
#
# Eric approved this runner, for this game only, in the Tart VM: a planner model writes the whole
# password and Wrangle types it into the game's password box. It is not general planner-written text.
# Each round it reads the rules (page text plus a screenshot for the visual ones: CAPTCHA, map,
# chess, colour), asks the model for a password that satisfies every rule at once, sets it, and
# repeats until the highest rule stops rising. The model runs on the host; no key enters the VM.
#
#   ruby bench/password_game.rb [--model provider:model[:effort]] [--expert SPEC|none] [--expert-rules 16]
#                               [--minutes 15] [--stall N] [--no-show]
# The main model (default DeepSeek V4.1 Flash on Baseten) plays every round; the expert (default
# gpt-6.3-astra at medium) is called only while one of --expert-rules is the first failing rule.
# It keeps guessing until the time is up; --stall N also stops after N rounds with no new rule and
# no new guess (off by default).
require "cgi"
require "date"
require "fileutils"
require "json"
require "net/http"
require "open3"
require "optparse"
require "shellwords"
require "time"

module PasswordGame
  ROOT = File.expand_path("..", __dir__)
  VM = ENV.fetch("WRANGLE_VM", "wrangle-bench")
  URL = "https://neal.fun/password-game/"
  SESSION = "pg"

  # Writes one overlay line without blocking: the FIFO is opened non-blocking, so with no overlay
  # reading it the open fails and the line is dropped (a plain redirect would wait forever).
  NONBLOCKING_WRITE = <<~'SH'.chomp
    f="$(getconf DARWIN_USER_TEMP_DIR)wrangle-overlay.fifo"; [ -p "$f" ] && [ ! -L "$f" ] && perl -MFcntl -e 'sysopen(my $fh, $ARGV[0], O_WRONLY|O_NONBLOCK|O_NOFOLLOW) or exit 0; syswrite($fh, "$ARGV[1]\n")' "$f" "$1"
  SH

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
  # Every scroll is smooth, so a person watching can follow it. Each returns how far it moves in
  # pixels, and the runner waits for it to settle only when it moved (screenshots and clicks need the
  # page still). WHERE is "center", or "top" for the element 10px below the top edge.
  # Every scroll is smooth, so a person watching can follow it, and happens only when needed: if every
  # element passed (one, or a list such as all failing rules) is already fully on screen, the page
  # stays put. Otherwise the first one goes to WHERE ("center", or "top" for 10px below the top edge).
  # Returns the signed distance moved in pixels.
  SMOOTH = "(function (els, where) { els = [].concat(els).filter(Boolean); if (!els.length) return 0; " \
           "if (els.every(function (e) { var b = e.getBoundingClientRect(); " \
           "return b.top >= 0 && b.bottom <= innerHeight; })) return 0; " \
           "var r = els[0].getBoundingClientRect(); " \
           "var y = where === 'center' ? r.top - (innerHeight - r.height) / 2 : r.top - 10; " \
           "var to = Math.max(0, Math.min(scrollY + y, document.documentElement.scrollHeight - innerHeight)); " \
           "var delta = to - scrollY; window.scrollTo({top: to, behavior: 'smooth'}); return Math.round(delta); })"
  SETTLE = 0.7

  # Waits for a scroll to settle (screenshots and clicks need the page still), and shows the overlay's
  # up or down badge beside the pointer while it moves.
  def smooth_scroll(selector_js, where)
    delta = js("#{SMOOTH}(#{selector_js}, #{where.to_json})").to_f
    return if delta.abs <= 3

    overlay_line("scroll #{delta.positive? ? "down" : "up"}") if @show
    sleep SETTLE
  end

  BOX = 'document.querySelector(".ProseMirror, [contenteditable]")'

  def show_box = smooth_scroll(BOX, "center")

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

  # Character offsets (code points) of the given letters in the box that are not inside <strong> or
  # <b>. The game counts Y as a vowel, so the letters come from the model (default "aeiouy").
  def plain_letters(letters)
    script = "(function () { var box = document.querySelector('.ProseMirror, [contenteditable]'); " \
             "if (!box) return '[]'; var out = [], i = 0, w = document.createTreeWalker(box, 4); " \
             "var want = new RegExp('[#{letters}]', 'i'); " \
             "for (var n = w.nextNode(); n; n = w.nextNode()) { var bold = n.parentElement.closest('strong, b'); " \
             "Array.from(n.data).forEach(function (c) { if (want.test(c) && !bold) out.push(i); i++; }); } " \
             "return JSON.stringify(out); })()"
    JSON.parse(js(script))
  rescue JSON::ParserError
    []
  end

  def box_text = js('document.querySelector(".ProseMirror, [contenteditable]")?.textContent || ""')

  def runs(offsets) = offsets.slice_when { |a, b| b != a + 1 }.map { [_1.first, _1.last + 1] }

  # Bolding the whole password is one select and one click, and bold consonants break no rule, so
  # that goes first. Then only letters the page still shows as not bold get selected (Bold on a run
  # that is already bold would unbold it), up to three passes, each from a fresh read of the box.
  def bold_letters(letters, length: nil)
    letters = letters.to_s.downcase.delete("^a-z")
    letters = "aeiouy" if letters.empty?
    bold_ranges([[0, length]]) if length&.positive? && plain_letters(letters).any?
    3.times do
      ranges = runs(plain_letters(letters))
      break if ranges.empty?

      bold_ranges(ranges)
    end
  end

  # Each run: put the box back on screen, observe, select the run, click the game's Bold button.
  # Rules reflow the page between steps, so every pair starts from a fresh observation.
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

  # The first failing rule (".rule-error", newest first) goes at the top of the window, at the page's
  # own zoom; a tall rule (the chessboard) may still run past the bottom edge.
  FRAME = '(function () { var e = Array.from(document.querySelectorAll(".rule-error")); ' \
          'return e.length ? e : [document.querySelector(".ProseMirror, [contenteditable]")]; })()'

  def frame
    # Fill the screen, whatever size the VM's display is (tart set --display).
    fill = 'tell application "Safari" to set bounds of front window to {0, 25, item 3 of screen, item 4 of screen}'
    guest("osascript", "-e", 'tell application "Finder" to set screen to bounds of window of desktop', "-e", fill)
    smooth_scroll(FRAME, "top")
  end

  def js(source)
    guest("osascript", "-e",
          "tell application \"Safari\" to do JavaScript #{source.to_json} in current tab of front window")
      .first.strip
  end

  # Numbers of the rules the game currently marks as failing.
  FAILING = 'JSON.stringify(Array.from(document.querySelectorAll(".rule-error"))' \
            '.map(e => parseInt((e.innerText.match(/Rule (\\d+)/) || [])[1])).filter(Boolean))'

  def failing_rules
    JSON.parse(js(FAILING))
  rescue JSON::ParserError
    []
  end

  # The Street View iframe, and where it sits on screen once scrolled (read after the scroll settles).
  STREET_FRAME = "Array.from(document.querySelectorAll('iframe')).find(x => /google\\.[^/]+\\/maps/.test(x.src))"
  STREET = "(function () { var f = #{STREET_FRAME}; if (!f) return 'null'; var r = f.getBoundingClientRect(); " \
           "var top = window.screenY + (window.outerHeight - window.innerHeight); " \
           "return JSON.stringify({x: window.screenX + r.left, y: top + r.top, w: r.width, h: r.height}); })()".freeze

  DRAG = "/tmp/pg-drag"
  GUEST_LIB = "/Volumes/My Shared Files/wrangle/lib"
  OVERLAY_PID = "/tmp/wrangle-overlay.pid"

  # So a person watching the VM sees it work: Wrangle glides the pointer to each control, and the
  # overlay draws a ripple for each click and a caption for the keys typed (secret fields show only
  # a count). The drags move the real cursor. Same overlay as bench/run.rb --record.
  def start_overlay
    ENV["WRANGLE_VM_SHOW_POINTER"] = "1"
    ENV["WRANGLE_POINTER_WAIT"] = "1"
    ruby = ENV.fetch("WRANGLE_VM_RUBY", "/Users/admin/.rbenv/versions/4.0.10/bin/ruby")
    launcher = "require 'wrangle/swift_tool'; " \
               "exec(*Wrangle::SwiftTool.command(File.join(#{GUEST_LIB.dump}, 'wrangle/macos/overlay.swift')))"
    start = "nohup #{ruby.shellescape} -I #{GUEST_LIB.shellescape} -e #{launcher.shellescape}"
    guest("bash", "-c", "[ -f #{OVERLAY_PID} ] && kill -0 $(cat #{OVERLAY_PID}) 2>/dev/null && exit 0; " \
                        "#{start} >/tmp/wrangle-overlay.log 2>&1 & echo $! > #{OVERLAY_PID}")
  end

  def ensure_drag_tool
    return if guest("test", "-x", DRAG).last.zero?

    guest("swiftc", "-O", File.join(File.dirname(GUEST_LIB), "bench", "drag.swift"), "-o", DRAG)
  end

  # Street View shows one direction at a time, so look around: drag the panorama a third of the view
  # at a time with the real mouse and capture each heading.
  def street_views(turns: 3)
    smooth_scroll(STREET_FRAME, "center")
    box = JSON.parse(js(STREET))
    return [] unless box

    cx = box["x"] + (box["w"] / 2)
    cy = box["y"] + (box["h"] / 2)
    swing = box["w"] / 3
    turns.times.map do
      guest(DRAG, (cx + (swing / 2)).round.to_s, cy.round.to_s, (cx - (swing / 2)).round.to_s, cy.round.to_s, "24")
      sleep 1.2
      capture
    end
  rescue JSON::ParserError, TypeError
    []
  end

  def screenshot
    frame
    capture
  end

  def capture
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

  # Remembers each guess whose rule is still failing. True when one of them is new.
  def new_rejection?(rejected, answers, failing)
    return false unless answers.is_a?(Hash)

    answers.select { |rule, value| failing.include?(rule.to_i) && !value.to_s.strip.empty? }.map do |rule, value|
      guess = value.to_s.strip
      next false if rejected[rule.to_i].any? { _1.casecmp?(guess) }

      rejected[rule.to_i] << guess
      true
    end.any?
  end

  def rejected_text(rejected)
    return "" if rejected.empty?

    listed = rejected.map { |rule, answers| "Rule #{rule}: #{answers.join(", ")}" }.join("; ")
    "Answers the game already rejected (never reuse them; pick a different answer): #{listed}"
  end

  def ask(model, password, rules, facts, pngs, rejected: {}, hints: {})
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
      The first image is the page; any further images are the Street View for the country rule,
      panned to different headings. Look for signs, scripts, plates, road markings and landmarks.
      Caterpillars (🐛) only matter after a rule says Paul has hatched: from then on keep between 4 and 8
      in every password (he eats one about every 20 seconds and starves with none; too many overfeed
      him). Before that rule appears, never put a caterpillar in the password.
      #{rejected_text(rejected)}
      #{hint_lines(hints)}
      When the rules require bold letters, set bold_letters to every letter that must be bold (for
      vowels the game also counts Y; letters it still wants bold are shown in red in the screenshot).
      The runner applies the formatting; leave bold_letters empty otherwise.
      In answers, give your answer for each rule that is a guess (country, chess move, CAPTCHA, colour)
      keyed by rule number, so a rejected guess is not repeated.
      Reply with JSON only: {"password": "...", "bold_letters": "", "answers": {"14": "..."},
      "notes": "one line on anything you could not satisfy"}
    PROMPT
    json_reply(complete(model, prompt, pngs))
  end

  # Expert answers are strings to copy; a lookup (YouTube) gives { text: "..." } to read as is.
  def hint_lines(hints)
    hints.map do |rule, answer|
      answer.is_a?(Hash) ? answer[:text] : "A stronger model solved Rule #{rule}: use exactly #{answer.inspect}."
    end.join("\n")
  end

  # --- rule 24: a YouTube video of an exact length -------------------------------------------------

  # Links to YouTube videos on the current page, each with the durations (M:SS) shown nearest to it.
  VIDEO_LINKS = <<~JS
    (function () {
      var out = {}, dur = /\b\d{1,2}:\d{2}(?::\d{2})?\b/g;
      Array.from(document.querySelectorAll('a[href]')).forEach(function (a) {
        var m = a.href.match(/(?:youtube.com/watch?v=|youtu.be/)([\w-]{11})/);
        if (!m || out[m[1]]) return;
        for (var n = a, i = 0; n && i < 8; n = n.parentElement, i++) {
          var found = (n.innerText || '').match(dur);
          if (found) { out[m[1]] = found; return; }
        }
      });
      return JSON.stringify(out);
    })()
  JS

  def video_length(body)
    minutes = body[/(\d+)\s*minutes?/i, 1].to_i
    seconds = body[/(\d+)\s*seconds?/i, 1].to_i
    format("%<m>d:%<s>02d", m: minutes, s: seconds)
  end

  # Opens a search in a new tab of the game window, reads the video links, and closes the tab so
  # Safari is back on the game.
  def search_videos(url)
    guest("osascript", "-e", "tell application \"Safari\" to tell front window to set current tab to " \
                             "(make new tab with properties {URL:#{url.to_json}})")
    20.times do
      break if js("document.readyState") == "complete"

      sleep 0.5
    end
    sleep 2
    JSON.parse(js(VIDEO_LINKS))
  rescue JSON::ParserError
    {}
  ensure
    guest("osascript", "-e", 'tell application "Safari" to close current tab of front window')
  end

  # IDs least likely to break another rule: digits add to the digit sum, uppercase Roman numeral
  # letters change the product, and other capitals can form element symbols.
  def video_score(id) = id.scan(/\d/).sum(&:to_i) + (10 * id.scan(/[IVXLCDM]/).size) + id.scan(/[A-Z]/).size

  # Google's video results first, YouTube's own search if Google shows nothing (a consent page or a
  # captcha). The candidates are cached per length and the game's rejections are left out.
  def youtube_hints(state, seen, rejected)
    rule, body = seen.find { |_, text| text =~ /YouTube/i }
    return {} unless rule && failing_rules.include?(rule)

    length = video_length(body)
    state[:videos] ||= {}
    state[:videos][length] ||= begin
      hud(state, "searching Google for a #{length} YouTube video")
      query = CGI.escape("\"#{length}\" youtube")
      found = search_videos("https://www.google.com/search?tbm=vid&q=#{query}")
      found = search_videos("https://www.youtube.com/results?search_query=#{query}") if found.empty?
      found.select { |_, durations| durations.include?(length) }.keys.sort_by { video_score(_1) }
    end
    tried = rejected[rule].to_a.join(" ")
    ids = state[:videos][length].reject { tried.include?(_1) }.first(5)
    return {} if ids.empty?

    { rule => { text: "Rule #{rule}: these YouTube videos are exactly #{length} long (found by search): " \
                      "#{ids.map { "youtu.be/#{_1}" }.join(", ")}. Put one of these URLs in the password " \
                      "exactly as written; prefer the first, or pick another if its digits or letters " \
                      "break another rule." } }
  end

  # A brief call to a stronger model for one hard rule (the chess puzzle by default), with just that
  # rule, the page screenshot and the answers the game already rejected. Its answer becomes a hint.
  def expert_answer(expert, rule, body, png, rejected)
    prompt = <<~PROMPT
      Solve one rule of The Password Game from the screenshot. Rule #{rule}: #{body}
      For a chess puzzle: read every piece square by square, note whose move it is, and give the single
      best move in standard algebraic notation (with + or # if it checks or mates).
      #{"The game already rejected: #{rejected.join(", ")}. Give a different answer." unless rejected.empty?}
      Reply with JSON only: {"answer": "..."}
    PROMPT
    json_reply(complete(expert, prompt, [png]))["answer"].to_s.strip
  end

  def json_reply(text) = JSON.parse(text[/\{.*\}/m])

  # MODEL is provider:model[:effort]: openai (Responses API, host key) or baseten (chat completions).
  def complete(spec, prompt, pngs)
    provider, model, effort = spec.split(":", 3)
    images = pngs.map { "data:image/png;base64,#{[_1].pack("m0")}" }
    case provider
    when "openai" then openai_text(model, effort || "medium", prompt, images)
    when "baseten" then chat_text("https://inference.baseten.co/v1/chat/completions", "BASETEN_API_KEY",
                                  model, prompt, images)
    else raise ArgumentError, "unknown provider #{provider.inspect} (openai: or baseten:)"
    end
  end

  def post_json(url, key, body)
    uri = URI(url)
    request = Net::HTTP::Post.new(uri, "Authorization" => "Bearer #{ENV.fetch(key)}",
                                       "Content-Type" => "application/json")
    request.body = body.to_json
    reply = Net::HTTP.start(uri.host, uri.port, use_ssl: true, read_timeout: 180) { _1.request(request) }
    raise "HTTP #{reply.code}" unless reply.is_a?(Net::HTTPSuccess)

    JSON.parse(reply.body)
  end

  def openai_text(model, effort, prompt, images)
    content = [{ "type" => "input_text", "text" => prompt }] +
              images.map { { "type" => "input_image", "image_url" => _1 } }
    reply = post_json("https://api.openai.com/v1/responses", "OPENAI_API_KEY",
                      { "model" => model, "reasoning" => { "effort" => effort },
                        "input" => [{ "role" => "user", "content" => content }] })
    reply["output"].flat_map { Array(_1["content"]) }.filter_map { _1["text"] }.join
  end

  def chat_text(url, key, model, prompt, images)
    content = [{ "type" => "text", "text" => prompt }] +
              images.map { { "type" => "image_url", "image_url" => { "url" => _1 } } }
    reply = post_json(url, key, { "model" => model, "max_tokens" => 4000,
                                  "messages" => [{ "role" => "user", "content" => content }] })
    reply.dig("choices", 0, "message", "content").to_s
  end

  # Asks the expert only when one of its rules is the first failing one, so it costs a call or two.
  def expert_hints(state, seen, png, rejected)
    expert = state[:expert]
    first = failing_rules.first
    return {} unless expert && state[:expert_rules].include?(first)

    hud(state, "asking #{pretty(expert)} (rule #{first})")
    state[:expert_calls] += 1
    body = seen.to_h[first]
    answer = expert_answer(expert, first, body, png, rejected[first])
    answer.empty? ? {} : { first => answer }
  rescue StandardError => e
    warn "expert: #{e.message[0, 120]}"
    {}
  end

  # The page, plus the Street View from several headings when the first failing rule is the country.
  def round_shots(seen)
    shots = [screenshot]
    first = failing_rules.first
    shots += street_views if seen.any? { |n, body| n == first && body.match?(/country/i) }
    shots
  end

  # Types the password into the game's box, unless the box already holds it (re-typing would wipe the
  # bold already applied), then bolds the letters asked for. The exit status of the act (0 if kept).
  def enter(password, bold: nil)
    show_box
    typed = if box_text == password
              0
            else
              ref = box_ref(actions("observe"))
              ref && !password.empty? ? wrangle("act", ref.to_s, "--text", password, "--session", SESSION).last : nil
            end
    bold_letters(bold, length: password.each_char.count) if typed&.zero? && bold
    sleep 1.5
    typed
  end

  # The game ends on a full-page banner (Paul starved or was overfed, the fire won). A dead game
  # accepts nothing, so the runner starts a new one instead of guessing into it.
  DEAD = '(document.querySelector("[class*=death]") || ' \
         '/HAS STARVED|HAS BEEN OVERFED|HAS BEEN SLAIN|BURNED/.test(document.body.innerText)) ? "dead" : "alive"'

  def game_over? = js(DEAD) == "dead"

  def new_game
    wrangle("close", "--session", SESSION)
    wrangle("open", URL, "--session", SESSION)
    sleep 2
  end

  # bench/recorder.swift records the guest's screen (with the overlay's pointer, ripples and captions)
  # until SIGINT, then the MP4 streams back to bench/results/videos/.
  def start_recording
    name = "password-game-#{Time.now.strftime("%Y%m%d-%H%M%S")}"
    file = "/tmp/wrangle-rec-#{name}"
    ruby = ENV.fetch("WRANGLE_VM_RUBY", "/Users/admin/.rbenv/versions/4.0.10/bin/ruby")
    source = File.join(File.dirname(GUEST_LIB), "bench", "recorder.swift")
    launcher = "require 'wrangle/swift_tool'; exec(*Wrangle::SwiftTool.command(#{source.dump}), #{"#{file}.mp4".dump})"
    guest("bash", "-c", "WRANGLE_OVERLAY_CURSOR=1 nohup #{ruby.shellescape} -I #{GUEST_LIB.shellescape} " \
                        "-e #{launcher.shellescape} >#{file}.log 2>&1 </dev/null & echo $! > #{file}.pid")
    sleep 3
    { name:, file: }
  end

  def stop_recording(recording)
    file = recording[:file]
    guest("bash", "-c", "kill -INT $(cat #{file}.pid) 2>/dev/null; for i in $(seq 1 100); do " \
                        "kill -0 $(cat #{file}.pid) 2>/dev/null || break; sleep 0.2; done")
    dir = File.join(ROOT, "bench", "results", "videos")
    FileUtils.mkdir_p(dir)
    path = File.join(dir, "#{recording[:name]}.mp4")
    system("tart", "exec", VM, "cat", "#{file}.mp4", out: path, err: File::NULL)
    guest("rm", "-f", "#{file}.mp4", "#{file}.pid", "#{file}.log")
    File.size?(path) ? path : nil
  end

  # --- the on-screen panel (overlay "hud" line) -----------------------------------------------------

  PRETTY = {
    "deepseek-ai/DeepSeek-V4.1-Flash-1214-Fast" => "DeepSeek V4.1 Flash (Baseten, fast)",
    "gpt-6.3-astra" => "GPT-6.3 Astra"
  }.freeze

  def pretty(spec)
    return "none" unless spec

    provider, model, effort = spec.split(":", 3)
    name = PRETTY.fetch(model, model)
    effort ||= "medium" if provider == "openai"
    [name, effort].compact.join(" · ")
  end

  # Writes one line to the guest overlay's FIFO (only a real FIFO, never through a symlink).
  def overlay_line(line)
    guest("bash", "-c", NONBLOCKING_WRITE, "_", line.tr("\n", " "))
  end

  # Called with the run's state hash; `now` is what the runner is doing this moment.
  def hud(state, now)
    return unless state[:show]

    elapsed = (Time.now - state[:started]).round
    rounds = state[:times]
    average = rounds.empty? ? "–" : "#{(rounds.sum / rounds.size).round(1)}s"
    lines = [
      "Wrangle × The Password Game",
      "model   #{pretty(state[:model])}",
      "expert  #{pretty(state[:expert])} (rules #{state[:expert_rules].join(", ")})",
      format("round %<round>d · rule %<rule>d · %<m>d:%<s>02d", round: state[:round], rule: state[:rule],
                                                                m: elapsed / 60, s: elapsed % 60),
      "last #{rounds.empty? ? "–" : "#{rounds.last.round(1)}s"} · avg #{average} · " \
      "calls #{state[:calls]} · expert #{state[:expert_calls]}",
      "now: #{now}",
      "bench: wrangler 21/22 desktop tasks, 6.1s median",
      "best ever here: rule 24"
    ]
    overlay_line("hud #{lines.join(" || ")}")
  rescue StandardError
    nil
  end

  def keep_going?(deadline, stall, flat, until_rule, best)
    Time.now < deadline && (stall.nil? || flat < stall) && (until_rule.nil? || best < until_rule)
  end

  # The letters to bold, or nil: the model names them; older replies only said bold_vowels.
  def bold_request(answer)
    bold = answer["bold_letters"].to_s.strip
    bold = "aeiouy" if bold.empty? && answer["bold_vowels"] == true
    bold.empty? ? nil : bold
  end

  # Before recording: the last run's session and every Safari window go, so the video starts on a
  # clean desktop instead of the previous game.
  def clean_slate
    wrangle("close", "--session", SESSION)
    guest("osascript", "-e", 'tell application "Safari" to close every window')
    sleep 1
  end

  def run(model:, expert:, expert_rules:, minutes:, stall:, show: true, record: false, until_rule: nil)
    @show = show
    start_overlay if show
    clean_slate
    recording = start_recording if record
    state = { started: Time.now, model:, expert:, expert_rules:, round: 0, rule: 0, times: [], calls: 0,
              expert_calls: 0, show: }
    hud(state, "opening the game")
    guest("osascript", "-e", 'tell application "Safari" to activate')
    wrangle("open", URL, "--session", SESSION)
    sleep 2
    log_path = File.join(ROOT, "bench", "results", "password-game-#{Time.now.strftime("%Y%m%d-%H%M%S")}.jsonl")
    deadline = Time.now + (minutes * 60)
    password = ""
    best = 0
    flat = 0
    known = facts
    rejected = Hash.new { |hash, key| hash[key] = [] }
    best_this_game = 0
    ensure_drag_tool
    round = 0
    while keep_going?(deadline, stall, flat, until_rule, best)
      round += 1
      state[:round] = round
      if game_over?
        puts "round #{round}  game over at rule #{best_this_game}; starting a new game"
        new_game
        password = ""
        rejected.clear
        best_this_game = 0
      end
      text, = wrangle("text", "--session", SESSION)
      seen = rules(text)
      started = Time.now
      hud(state, "reading the rules")
      shots = round_shots(seen)
      hints = expert_hints(state, seen, shots.first, rejected).merge(youtube_hints(state, seen, rejected))
      hud(state, "thinking (#{pretty(model).split(" (").first})")
      state[:calls] += 1
      answer = begin
        ask(model, password, seen, known, shots, rejected:, hints:)
      rescue StandardError => e
        { "password" => password, "notes" => "model error: #{e.message[0, 160]}" }
      end
      password = answer["password"].to_s.gsub(/[\u0000-\u001f\u007f]/, "")
      hud(state, bold_request(answer) ? "typing and bolding" : "typing the password")
      typed = enter(password, bold: bold_request(answer))
      reached = rules(wrangle("text", "--session", SESSION).first).map(&:first).max.to_i
      fresh = new_rejection?(rejected, answer["answers"], failing_rules)
      # A new guess at a rule that is still failing is progress by elimination, so it does not stall.
      flat = reached > best || fresh ? 0 : flat + 1
      best = [best, reached].max
      best_this_game = [best_this_game, reached].max
      state[:rule] = reached
      state[:times] << (Time.now - started)
      hud(state, "rule #{reached} reached")
      entry = { "round" => round, "rule" => reached, "best" => best, "seconds" => (Time.now - started).round(1),
                "typed" => typed, "password" => password, "answers" => answer["answers"],
                "views" => shots.size, "expert" => hints, "notes" => answer["notes"] }
      File.open(log_path, "a") { _1.puts(entry.to_json) }
      puts format("round %<round>2d  rule %<rule>2d  best %<best>2d  %<seconds>5.1fs  %<notes>s",
                  round:, rule: reached, best:, seconds: entry["seconds"], notes: answer["notes"].to_s[0, 90])
    end
    hud(state, "done: rule #{best} in #{round} rounds")
    puts "best rule #{best} in #{round} rounds (#{model}, expert #{expert || "none"}); log #{log_path}"
    best
  ensure
    if recording
      sleep 2 # end the video on the last rule reached
      puts "video #{stop_recording(recording) || "not saved"}"
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { model: "baseten:deepseek-ai/DeepSeek-V4.1-Flash-1214-Fast", expert: "openai:gpt-6.3-astra:medium",
              expert_rules: [16], minutes: 15, stall: nil, show: true }
  OptionParser.new do |parser|
    parser.on("--model SPEC", "provider:model[:effort], e.g. baseten:deepseek-ai/DeepSeek-V4.1-Flash-1214-Fast") do |m|
      options[:model] = m
    end
    parser.on("--expert SPEC", "stronger model for --expert-rules, or none") do |m|
      options[:expert] = m == "none" ? nil : m
    end
    parser.on("--expert-rules LIST", "rule numbers the expert solves (default 16, the chess puzzle)") do |list|
      options[:expert_rules] = list.split(",").map(&:to_i)
    end
    parser.on("--minutes N", Float) { |n| options[:minutes] = n }
    parser.on("--record", "record the VM screen to bench/results/videos/") { options[:record] = true }
    parser.on("--until-rule N", Integer, "stop once rule N appears") { |n| options[:until_rule] = n }
    parser.on("--no-show", "no pointer glide, click ripples or key captions in the VM") { options[:show] = false }
    parser.on("--stall N", Integer, "also stop after N rounds with no new rule or guess (off by default)") do |n|
      options[:stall] = n
    end
  end.parse!
  PasswordGame.run(**options)
end
