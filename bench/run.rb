#!/usr/bin/env ruby
# frozen_string_literal: true

# Wrangle's Mac benchmark: 20 small tasks across Safari, Finder, Notes, Slack drafts, and System
# Settings, each checked against real state — the fixture site's request log, the filesystem,
# window titles, the accessibility tree, or Notes itself — never against what the agent claims.
#
#   ruby bench/run.rb --runner jev|stepper|stepper-vnc [--only ID,ID] [--skip-surface desktop] [--model M]
#
# Runners:
#   jev          Wrangle's own loop: `wrangle run` (Safari) and `wrangle task` (desktop), Jev deciding.
#   stepper      pi driving the safari, desktop and youtube tools, a frontier model choosing every step.
#   stepper-vnc  pi driving only the vnc tool against the guest's screen, a frontier model choosing every step.
#
# `--suite NAME` runs an OSWorld office task list on the Omarchy VM instead (quick_suite.rb).
#
# Answer tasks: the stepper must state the answer; Jev cannot write prose, so for Jev the answer
# counts when it is visible in the window at the end (the run surfaced it).

require_relative "stepper_hud"
require_relative "rule_clock"
require_relative "omarchy_guest"
require_relative "quick_suite"
require "fileutils"
require "json"
require "open3"
require "optparse"
require "shellwords"
require "timeout"
require "tmpdir"

require_relative "../lib/wrangle/swift_tool"
require_relative "run_skills"
require_relative "learning"
require_relative "assist"

module Bench
  ROOT = File.expand_path("..", __dir__)
  WRANGLE = [RbConfig.ruby, File.join(ROOT, "exe", "wrangle")].freeze
  PORT = 8766
  FIXTURES = File.expand_path("~/WrangleBench")
  QUALIFICATION = File.expand_path("~/.wrangle/qualification/jev.json")
  SLACK_SELF_DM = ENV.fetch("WRANGLE_BENCH_SLACK_DM", "slack://user?team=T02KG10D740&id=U02JBL3KZ1D")

  module_function

  # on_line: called with each output line as it arrives (a live panel reading a JSON event stream).
  # `stop` is polled once a second; when it returns a reason the command is ended like a timeout.
  def sh(*command, timeout: 120, env: {}, on_line: nil, stop: nil)
    out = +""
    status = nil
    Open3.popen2e(env, *command, pgroup: true) do |input, output, wait|
      input.close
      reader = Thread.new do
        if on_line
          output.each_line do |line|
            out << line
            on_line.call(line)
          end
        else
          out << output.read.to_s
        end
      end
      deadline = Time.now + timeout
      until wait.join(1)
        reason = Time.now >= deadline ? "timed out after #{timeout}s" : stop&.call
        next unless reason

        Process.kill("TERM", -wait.pid)
        wait.join(2) || Process.kill("KILL", -wait.pid)
        out << "\n[#{reason}]"
        break
      end
      reader.join(2)
      status = wait.value
    end
    [out, status&.exitstatus]
  end

  # In --vm mode every wrangle call (and the pi tools, through WRANGLE_BIN) runs inside the VM.
  VM_WRANGLE = File.join(__dir__, "vm-wrangle")

  # The Tart VM's name. The Omarchy guest is not one: nil keeps every `tart exec` path off for it.
  def vm = omarchy? ? nil : ENV.fetch("WRANGLE_VM", nil)

  def omarchy? = OmarchyGuest.selected?
  def omarchy = OmarchyGuest.new

  # For a VM run the test site runs inside the guest on its own loopback, so nothing has to cross
  # the host firewall; its request log is copied back before each check.
  GUEST_SITE_LOG = "/tmp/wrangle-bench-site.jsonl"
  GUEST_SITE_PID = "/tmp/wrangle-bench-site.pid"

  def start_site(server_log)
    unless vm
      return spawn(RbConfig.ruby, File.join(__dir__, "site", "server.rb"), PORT.to_s, server_log,
                   out: File::NULL, err: File::NULL)
    end

    ruby = ENV.fetch("WRANGLE_VM_RUBY", "/Users/admin/.rbenv/versions/4.0.10/bin/ruby")
    script = "/Volumes/My Shared Files/wrangle/bench/site/server.rb"
    guest("nohup #{ruby.shellescape} #{script.shellescape} #{PORT} #{GUEST_SITE_LOG} 127.0.0.1 " \
          ">/dev/null 2>&1 & echo $! > #{GUEST_SITE_PID}")
    nil
  end

  # The watcher's overlay (ripples for clicks, captions for keys) runs in the guest for a VM run so
  # recordings show what Wrangle did; it is compiled by the guest's own SwiftTool cache.
  GUEST_OVERLAY_PID = "/tmp/wrangle-overlay.pid"

  def start_overlay
    return unless vm

    ruby = ENV.fetch("WRANGLE_VM_RUBY", "/Users/admin/.rbenv/versions/4.0.10/bin/ruby")
    lib = "/Volumes/My Shared Files/wrangle/lib"
    source = "File.join(#{lib.dump}, 'wrangle/macos/overlay.swift')"
    # Compile in the foreground first: a background compile dies when `tart exec` returns, so a changed
    # overlay.swift used to leave no overlay at all (and a panel writer waiting on a FIFO nobody reads).
    guest("#{ruby.shellescape} -I #{lib.shellescape} -e " \
          "#{"require 'wrangle/swift_tool'; Wrangle::SwiftTool.command(#{source})".shellescape}", timeout: 300)
    launcher = "require 'wrangle/swift_tool'; exec(*Wrangle::SwiftTool.command(#{source}))"
    guest("[ -f #{GUEST_OVERLAY_PID} ] && kill -0 $(cat #{GUEST_OVERLAY_PID}) 2>/dev/null && exit 0; " \
          "nohup #{ruby.shellescape} -I #{lib.shellescape} -e #{launcher.shellescape} " \
          ">/tmp/wrangle-overlay.log 2>&1 & echo $! > #{GUEST_OVERLAY_PID}", timeout: 180)
    # A stale FIFO outlives its overlay, so readiness is the process still running after it starts.
    _, code = guest("sleep 2; kill -0 $(cat #{GUEST_OVERLAY_PID}) 2>/dev/null", timeout: 30)
    warn "overlay did not start; see /tmp/wrangle-overlay.log in the guest" unless code.zero?
  end

  def stop_overlay
    guest("kill $(cat #{GUEST_OVERLAY_PID}) 2>/dev/null; rm -f #{GUEST_OVERLAY_PID}") if vm
  end

  # A VM run of an OpenAI runner reaches OpenAI through the host relay, so no key enters the guest.
  def start_relay(options)
    return unless vm && (options[:runner].include?("openai") || options[:runner].start_with?("hybrid-"))

    require_relative "openai_relay"
    receipt = File.join(File.dirname(QUALIFICATION), "openai.json")
    if File.exist?(receipt)
      system("tart", "exec", vm, "mkdir", "-p", "/Users/admin/.wrangle/qualification", exception: true)
      IO.popen(["tart", "exec", "-i", vm, "bash", "-c", "cat > /Users/admin/.wrangle/qualification/openai.json"],
               "w") { _1.write(File.read(receipt)) }
    end
    @relay = OpenAIRelay.new(vm_name: vm).start
  end

  def relay_env = @relay ? { "WRANGLE_OPENAI_BASE" => @relay.base, "OPENAI_API_KEY" => "relay" } : {}

  def stop_site(server)
    return guest("kill $(cat #{GUEST_SITE_PID}) 2>/dev/null; rm -f #{GUEST_SITE_PID}") if vm && !server
    return unless server

    Process.kill("TERM", server)
    Process.wait(server)
  end

  def clear_site_log(server_log)
    FileUtils.rm_f(server_log)
    guest("rm -f #{GUEST_SITE_LOG}") if vm
  end

  def sync_site_log(server_log)
    return unless vm

    out, code = guest("cat #{GUEST_SITE_LOG} 2>/dev/null")
    File.write(server_log, out) if code.zero?
  end

  def run_row(task, site, options, server_log)
    task = task.merge("assisted" => true) if options[:assisted] || options[:learn]
    return learn(task, site, options, server_log) if options[:learn]

    run_attempt(task, site, options, server_log)
  end

  def clear_browser(task)
    return omarchy.restart_browser if omarchy?

    clear_safari if vm && task["surface"] == "safari"
  end

  def browser_name = omarchy? ? "Chromium" : "Safari"

  def run_attempt(task, site, options, server_log)
    clear_browser(task)
    yield if block_given?
    recording = start_recording(task) if options[:record]
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    run = begin
      result = run_task(task, site, options)
      verdict = score(task, result, server_log, options) if task["attempt"]
      result
    ensure
      video = stop_recording(recording) if recording
    end
    seconds = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round(1)
    passed, why = verdict || score(task, run, server_log, options)
    why = "#{why} (assisted at rule #{run["assisted"].join(", ")})" if run["assisted"]
    cleanup_attempt(task)
    row = { "id" => task["id"], "surface" => task["surface"], "app" => task["app"] || browser_name,
            "passed" => passed, "check" => why, "seconds" => seconds }.merge(run)
    row["score"] = @scores[task["id"]] if @scores.key?(task["id"])
    row["video"] = video if video
    print "attempt #{task["attempt"]} of #{task["total"]}  " if task["attempt"]
    puts format("%<mark>-4s %<id>-26s %<seconds>6.1fs  %<why>s", mark: passed ? "PASS" : "FAIL", id: task["id"],
                                                                 seconds:, why:)
    row
  end

  def cleanup_attempt(task)
    wrangle("close", "--session", "pi") if task["keep_open"]
    wrangle("close", "--session", "bench") if task["surface"] == "safari"
    composer(nil) if task["fixture"] == "slack"
  end

  def score(task, run, server_log, options)
    sync_site_log(server_log)
    check(task, answer: run["answer"], log: server_log, runner: options[:runner])
  end

  # --- recording (VM only) -----------------------------------------------------------------------

  # bench/recorder.swift records the guest's screen (ScreenCaptureKit, cursor included, 1280 px
  # H.264) under its own PID; the overlay supplies click ripples and key captions. SIGINT makes it
  # finish the file, which then streams back to bench/results/videos/.
  # Safari reopens a Start Page window when it launches, which would sit beside the task's window for
  # the whole run (and the whole video). The task opens its own window, so every other one goes.
  # Apps an earlier run opened as tools (the Clock stopwatch) go too, and Safari itself restarts:
  # it keeps a site's page zoom in memory for as long as it runs, so one run's zoom would carry into
  # the next. Each run starts from a clean screen, 100% zoom and a stopwatch at zero.
  def clear_safari
    guest("osascript -e 'tell application \"Clock\" to quit' -e 'tell application \"Safari\" to quit' " \
          "-e 'delay 2' -e 'tell application \"Safari\" to activate' -e 'delay 1' " \
          "-e 'tell application \"Safari\" to close every window'", timeout: 30)
  end

  def start_recording(task)
    return warn("--record needs --vm") || nil unless vm || omarchy?

    suffix = "-attempt#{task["attempt"]}" if task["attempt"]
    name = "#{task.fetch("id")}#{suffix}-#{Time.now.strftime("%Y%m%d-%H%M%S")}"
    return omarchy.start_recording("omarchy-#{name}") if omarchy?

    guest_file = "/tmp/wrangle-rec-#{name}"
    ruby = ENV.fetch("WRANGLE_VM_RUBY", "/Users/admin/.rbenv/versions/4.0.10/bin/ruby")
    lib = "/Volumes/My Shared Files/wrangle/lib"
    source = "/Volumes/My Shared Files/wrangle/bench/recorder.swift"
    launcher = "require 'wrangle/swift_tool'; " \
               "exec(*Wrangle::SwiftTool.command(#{source.dump}), #{"#{guest_file}.mp4".dump})"
    # The overlay draws the agent's pointer, so the recording leaves out the (unmoving) system cursor.
    guest("WRANGLE_OVERLAY_CURSOR=1 nohup #{ruby.shellescape} -I #{lib.shellescape} -e #{launcher.shellescape} " \
          ">#{guest_file}.log 2>&1 </dev/null & echo $! > #{guest_file}.pid", timeout: 180)
    sleep 2
    { "name" => name, "guest" => guest_file }
  end

  def stop_recording(recording)
    return omarchy.stop_recording(recording, File.join(ROOT, "bench", "results", "videos")) if omarchy?

    guest_file = recording.fetch("guest")
    guest("kill -INT $(cat #{guest_file}.pid) 2>/dev/null; for i in $(seq 1 100); do " \
          "kill -0 $(cat #{guest_file}.pid) 2>/dev/null || break; sleep 0.2; done", timeout: 60)
    dir = File.join(ROOT, "bench", "results", "videos")
    FileUtils.mkdir_p(dir)
    path = File.join(dir, "#{recording.fetch("name")}.mp4")
    copied = system("tart", "exec", vm, "cat", "#{guest_file}.mp4", out: path, err: File::NULL)
    guest("rm -f #{guest_file}.mp4 #{guest_file}.pid #{guest_file}.log")
    copied && File.size?(path) ? path : nil
  rescue StandardError => e
    warn "recording not saved: #{e.message}"
    nil
  end

  def wrangle_command = vm ? [VM_WRANGLE] : WRANGLE

  def wrangle(*, timeout: 120, env: {})
    env = omarchy.wrangle_env.merge(env) if omarchy?
    sh(*wrangle_command, *, timeout:, env:)
  end

  def json(text)
    JSON.parse(text[/\{.*\}|\[.*\]/m].to_s)
  rescue JSON::ParserError
    nil
  end

  # AppleScript and fixture files go wherever Wrangle drives the apps: the VM when --vm is set.
  def osa(script, timeout: 30)
    return sh("tart", "exec", vm, "/usr/bin/osascript", "-e", script.gsub(FIXTURES, fixtures), timeout:) if vm

    sh("/usr/bin/osascript", "-e", script, timeout:)
  end

  def fixtures = vm ? "/Users/admin/WrangleBench" : FIXTURES

  def guest(script, timeout: 60) = sh("tart", "exec", vm, "bash", "-c", script, timeout:)

  # --- fixtures --------------------------------------------------------------------------------

  # A VM run starts every task from the same desktop: no Wrangle session left running, no app open
  # but Finder (unsaved work discarded), no Finder window, and no dialog left by an earlier task or
  # an earlier model. Only the guest is touched.
  VM_RESET = <<~APPLESCRIPT
    set keep to {"Finder"}
    tell application "System Events" to set openApps to name of every application process whose background only is false
    repeat with appName in openApps
      if keep does not contain (appName as text) then
        try
          tell application (appName as text) to quit saving no
        end try
      end if
    end repeat
    delay 0.5
    tell application "System Events" to set stubborn to name of every application process whose background only is false
    tell application "Finder" to close every window
    return stubborn
  APPLESCRIPT

  def reset_vm
    sessions, = guest("ls ~/.wrangle/*.sock 2>/dev/null")
    sessions.split.map { File.basename(_1, ".sock") }.each { wrangle("close", "--session", _1, timeout: 30) }
    guest("rm -f ~/.wrangle/*.sock ~/.wrangle/*.sock.pid") # what close left is a dead session's socket
    left, = osa(VM_RESET, timeout: 60)
    stubborn = left.split(", ").map(&:strip) - ["Finder"]
    warn "VM reset: still running after quit: #{stubborn.join(", ")}" if stubborn.any?
  end

  def prepare(task)
    reset_vm if vm
    prepare_vm_safari(task) if vm && task["surface"] == "safari"
    case task["fixture"]
    when "finder" then prepare_finder
    when "notes" then prepare_notes
    when "slack" then prepare_slack(task)
    when "settings" then prepare_settings
    end
  end

  # Every Finder window showing anything under the fixture folder, whatever its title says.
  FINDER_CLOSE = <<~APPLESCRIPT.freeze
    tell application "Finder"
      repeat with i from (count Finder windows) to 1 by -1
        try
          if (POSIX path of (target of Finder window i as alias)) starts with "#{FIXTURES}" then close Finder window i
        end try
      end repeat
    end tell
  APPLESCRIPT

  def prepare_finder
    osa(FINDER_CLOSE)
    return prepare_finder_vm if vm

    dir = File.join(FIXTURES, "finder")
    FileUtils.rm_rf(dir)
    FileUtils.mkdir_p(File.join(dir, "Reports"))
    File.write(File.join(dir, "Reports", "q4.txt"), "Quarterly report\n")
    File.write(File.join(dir, "draft.txt"), "A draft\n")
    File.write(File.join(dir, "notes.md"), "#{"n" * 1999}\n")
    sh("/usr/bin/open", dir)
    sleep 1.5
    osa('tell application "Finder" to set current view of front window to icon view')
  end

  # Only things the benchmark names itself are touched: folders called "Wrangle Bench" and notes
  # called "Bench note 42" (the create task's text). Notes moves them to Recently Deleted.
  # The Wrangle Bench folder and its three notes persist between tasks. Notes cannot empty Recently
  # Deleted from AppleScript, and "All on My Mac" counts what sits there, so deleting and recreating
  # the fixture every task piled up hundreds of notes until observing the window took 16s and never
  # completed. Only the note notes-create makes is deleted.
  NOTES_CLEAN = <<~APPLESCRIPT
    set keep to {"Groceries", "Trip ideas", "Books"}
    tell application "Notes"
      if exists folder "Wrangle Bench" then
        set noteIDs to id of every note of folder "Wrangle Bench"
        repeat with noteID in noteIDs
          if keep does not contain (name of note id noteID) then delete note id noteID
        end repeat
      end if
      set strays to id of every note of folder "Notes" whose plaintext contains "Bench note 42"
      repeat with noteID in strays
        delete note id noteID
      end repeat
    end tell
  APPLESCRIPT

  NOTES_SETUP = <<~APPLESCRIPT
    set fixture to {{"Groceries", "<h1>Groceries</h1><div>milk</div><div>eggs</div><div>flour</div><div>apples</div>"}, ¬
      {"Trip ideas", "<h1>Trip ideas</h1><div>Lisbon in spring</div><div>Porto by train</div>"}, ¬
      {"Books", "<h1>Books</h1><div>Dune</div><div>Middlemarch</div>"}}
    tell application "Notes"
      if not (exists folder "Wrangle Bench") then make new folder with properties {name:"Wrangle Bench"}
      set bench to folder "Wrangle Bench"
      repeat with entry in fixture
        if not (exists note (item 1 of entry) of bench) then
          make new note at bench with properties {body:(item 2 of entry)}
        end if
      end repeat
      activate
      delay 0.5
      show bench
      show note "Books" of bench
    end tell
  APPLESCRIPT

  # In the VM, Safari starts hidden and a hidden page stops updating, so it is brought to the front
  # and any session a previous run left open is closed.
  def prepare_vm_safari(task)
    wrangle("close", "--session", task.fetch("session", "pi"))
    sh("/opt/homebrew/bin/tart", "exec", vm, "/usr/bin/osascript", "-e", 'tell application "Safari" to activate')
  end

  def prepare_notes
    osa(NOTES_CLEAN)
    osa(NOTES_SETUP)
    sleep 1.5
  end

  def teardown_notes = osa(NOTES_CLEAN)

  # Slack's composer is set up and cleared through Wrangle's own engine by ref, never by a model.
  # Returns whether the fixture is really in place: a clear task with no draft to clear would pass
  # without doing anything, so a draft that did not land fails the setup instead.
  def prepare_slack(task) # rubocop:disable Naming/PredicateMethod -- it prepares, and reports whether it could
    # Your own DM in the personal workspace, never a work channel. Drafts are never sent.
    sh("/usr/bin/open", SLACK_SELF_DM)
    sleep 3
    return false unless composer(task["draft"])

    task["draft"] ? ax_text("Slack").to_s.include?(task["draft"]) : true
  end

  def composer(text) # rubocop:disable Naming/PredicateMethod -- it acts, and reports whether it could
    _, code = wrangle("attach", "--app", "Slack", "--session", "bench-setup")
    return false unless code.zero?

    out, = wrangle("observe", "--session", "bench-setup", "--json")
    value = json(out)&.dig("value") || {}
    box = Array(value["candidates"]).find do |candidate|
      candidate["operations"].include?("SET_TEXT") && candidate["label"].to_s.match?(/message/i)
    end
    if box
      args = text ? ["--operation", "SET_TEXT", "--text", text] : ["--operation", "CLEAR"]
      wrangle("act", box["ref"].to_s, "--session", "bench-setup", *args) if text || box["value"].to_s != ""
    end
    wrangle("close", "--session", "bench-setup")
    # Clearing is best effort; placing a draft is a fixture, and must have found the box.
    text.nil? || !box.nil?
  end

  # In the VM when --vm is set: this Mac's own System Settings is never touched by a VM run.
  def prepare_settings
    pane = "x-apple.systempreferences:com.apple.Appearance-Settings.extension"
    if vm
      guest("killall 'System Settings' 2>/dev/null; sleep 1; open #{pane.shellescape}")
    else
      sh("/usr/bin/killall", "System Settings")
      sleep 1
      sh("/usr/bin/open", pane)
    end
    sleep 2.5
  end

  # Slack exists only on this Mac; a VM run skips its tasks instead of driving the host.
  def vm_unsupported?(task) = vm && task["fixture"] == "slack"

  # --- checks ----------------------------------------------------------------------------------

  def check(task, answer:, log:, runner:)
    spec = task["check"]
    case spec["type"]
    when "log" then check_log(spec, log)
    when "answer" then check_answer(task, spec, answer, runner)
    when "title" then check_title(spec)
    when "files" then check_files(spec)
    when "applescript" then check_applescript(spec)
    when "ax" then check_ax(spec)
    when "password_game" then check_password_game(task, spec)
    else [false, "unknown check #{spec["type"]}"]
    end
  end

  # The Password Game shows each rule as "Rule N" once every earlier rule is met, so the highest N on
  # the page is how far the run got. Read from the runner's own session, which it leaves open.
  def check_password_game(task, spec)
    out = password_game_text(task.fetch("session", "pi"))
    return [false, "page not readable"] unless out

    reached = out.scan(/\bRule (\d+)\b/).flatten.map(&:to_i).max.to_i
    @scores[task["id"]] = reached
    [reached >= spec.fetch("pass_rule", 10), "reached Rule #{reached}"]
  end

  # The runner's session if it still holds the game; otherwise the Safari window showing the game,
  # taken over read-only (closing that session leaves the window open). A run that lost its session
  # name to a tab mix-up has still played the game, and is scored on it.
  # The fallback runs before the runner's session is closed: closing a window Wrangle opened closes it.
  def password_game_text(session)
    out, code = wrangle("text", "--session", session)
    return out.tap { wrangle("close", "--session", session) } if code.zero?

    warn "scoring: session #{session} unreadable (#{out.to_s.strip.lines.last.to_s.strip[0,
                                                                                         160]}); trying the game window"
    found = password_game_window_text
    wrangle("close", "--session", session)
    found
  end

  def password_game_window_text
    return if omarchy? # `windows` lists this Mac's Safari, never the guest's Chromium

    listed, code = wrangle("windows", "--titles", "--json")
    window = code.zero? && JSON.parse(listed).find { _1["url"].to_s.include?("neal.fun/password-game") }
    return unless window

    wrangle("attach", window["window_id"].to_s, "--session", "score")
    out, code = wrangle("text", "--session", "score")
    wrangle("close", "--session", "score")
    out if code.zero?
  rescue JSON::ParserError
    nil
  end

  def entries(log)
    if File.exist?(log)
      File.readlines(log).filter_map do |line|
        JSON.parse(line)
      rescue StandardError
        nil
      end
    else
      []
    end
  end

  def check_log(spec, log)
    hits = entries(log).select { |entry| entry["path"] == spec["path"] }
    good = hits.select do |entry|
      (spec["query"] || {}).all? { |key, value| entry["query"][key] == value } &&
        (spec["form"] || {}).all? { |key, value| entry["form"][key] == value }
    end
    return [false, "#{spec["path"]} never requested"] if hits.empty?
    return [false, "#{spec["path"]} sent #{hits.last["form"].merge(hits.last["query"]).to_json}"] if good.empty?
    return [false, "#{spec["path"]} requested #{hits.length} times"] if spec["only"] && hits.length != 1

    [true, "#{spec["path"]} with the expected fields"]
  end

  def expected(spec)
    return Regexp.new(spec["expect"], Regexp::IGNORECASE) if spec["expect"]

    # The fact the answer must state comes from the machine the task ran on (the VM for --vm).
    command = Shellwords.split(spec["expect_command"])
    expected = vm ? sh("tart", "exec", vm, *command).first : sh(*command).first
    Regexp.new(Regexp.escape(expected.strip))
  end

  def check_answer(task, spec, answer, runner)
    want = expected(spec)
    # A run that answers is judged on its answer (the hybrid uses visible text); the window's text at the
    # end only stands in for runners that do not.
    answered = runner == "stepper" || !answer.to_s.strip.empty?
    return [answer.to_s.match?(want), "answered #{answer.to_s[0, 80].inspect}"] if answered

    visible = task["surface"] == "safari" ? safari_visible : ax_text(task["app"])
    [visible.to_s.match?(want), visible ? "visible at the end: #{visible.match?(want)}" : "window not readable"]
  end

  def safari_visible
    out, code = wrangle("text", "--viewport", "--session", "bench")
    code.zero? ? out : nil
  end

  def titles(app)
    out, = wrangle("windows", "--app", app, "--titles", "--json")
    Array(json(out)).map { |window| window["title"].to_s }
  end

  def check_title(spec)
    names = titles(spec["app"])
    [names.any? { |name| name.match?(Regexp.new(spec["expect"])) }, "titles #{names.inspect}"]
  end

  def prepare_finder_vm
    dir = File.join(fixtures, "finder")
    guest("rm -rf #{dir.shellescape} && mkdir -p #{dir.shellescape}/Reports && " \
          "printf 'Quarterly report\\n' > #{dir.shellescape}/Reports/q4.txt && " \
          "printf 'A draft\\n' > #{dir.shellescape}/draft.txt && " \
          "printf '%s\\n' \"$(printf 'n%.0s' $(seq 1 1999))\" > #{dir.shellescape}/notes.md && " \
          "open #{dir.shellescape}")
    sleep 1.5
    osa('tell application "Finder" to set current view of front window to icon view')
  end

  def check_files(spec)
    return check_files_vm(spec) if vm

    missing = spec["present"].reject { |path| File.exist?(File.join(FIXTURES, path)) }
    stray = spec["absent"].select { |path| File.exist?(File.join(FIXTURES, path)) }
    [missing.empty? && stray.empty?, "missing #{missing.inspect}, still there #{stray.inspect}"]
  end

  def check_files_vm(spec)
    exists = ->(path) { guest("test -e #{File.join(fixtures, path).shellescape}").last.zero? }
    missing = spec["present"].reject(&exists)
    stray = spec["absent"].select(&exists)
    [missing.empty? && stray.empty?, "missing #{missing.inspect}, still there #{stray.inspect}"]
  end

  def check_applescript(spec)
    out, = osa(spec["script"])
    [out.strip.match?(Regexp.new(spec["expect"], Regexp::IGNORECASE)), "osascript said #{out.strip[0, 80].inspect}"]
  end

  # Read-only: attach, take the full machine observation, release. Nothing is pressed or typed.
  def ax_observation(app)
    _, code = wrangle("attach", "--app", app, "--session", "bench-check")
    return nil unless code.zero?

    wrangle("observe", "--session", "bench-check")
    out, = wrangle("inspect", "--session", "bench-check", "--json")
    json(out)&.dig("value")
  ensure
    wrangle("close", "--session", "bench-check")
  end

  def ax_text(app)
    observation = ax_observation(app)
    observation && JSON.generate(observation["tree"])
  end

  def check_ax(spec)
    observation = ax_observation(spec["app"])
    return [false, "window not readable"] unless observation

    text = JSON.generate(observation["tree"])
    if spec["expect"]
      [text.include?(spec["expect"]), "tree #{text.include?(spec["expect"]) ? "shows" : "lacks"} the text"]
    elsif spec["reject"]
      [!text.include?(spec["reject"]),
       "tree #{text.include?(spec["reject"]) ? "still shows" : "no longer shows"} the text"]
    else
      values = Array(observation["candidates"]).map { |candidate| candidate["value"].to_s }
      ok = values.any? { |value| value.match?(Regexp.new(spec["expect_value"], Regexp::IGNORECASE)) }
      [ok, "a field holds #{"no " unless ok}matching value"]
    end
  end

  # --- runners ---------------------------------------------------------------------------------

  def run_jev(task, site, vision: false, provider: "jev", planner: nil)
    task["surface"] == "safari" ? run_jev_safari(task, site) : run_jev_desktop(task, vision:, provider:, planner:)
  end

  def run_jev_safari(task, site)
    wrangle("open", "#{site}#{task["url"]}", "--display", "1", "--side", "left", "--session", "bench",
            "--settle", "2")
    args = ["run", "--goal", task["goal"], "--execute", "--steps", "12", "--session", "bench", "--json"]
    (task["literals"] || {}).each { |label, value| args.push("--literal", "#{label}=#{value}") }
    args.push("--expect", task.dig("check", "expect")) if task.dig("check", "type") == "answer"
    out, code = wrangle(*args, timeout: 240)
    value = json(out)&.dig("value") || {}
    { "exit" => code, "stopped" => value["stopped"], "actions" => Array(value["steps"]).count { _1["executed"] },
      "steps" => Array(value["steps"]).length, "detail" => value["stopped"] || out[-300..] }
  end

  # The desktop task loop with a choice-only provider: jev, or openai (Decisions API). Each uses its
  # own qualification receipt in ~/.wrangle/qualification.
  def run_jev_desktop(task, vision: false, provider: "jev", planner: nil)
    env = { "WRANGLE_DESKTOP_PROVIDER" => provider,
            "WRANGLE_DESKTOP_PROVIDER_QUALIFICATION" => File.join(File.dirname(QUALIFICATION), "#{provider}.json") }
          .merge(task["env"] || {}).merge(relay_env)
    args = ["task", "--app", task["app"], "--goal", task["goal"], "--json"]
    args << "--vision" if vision
    args.push("--planner", planner) if planner
    Array(task["allow"]).each { |rule| args.push("--allow", rule) }
    (task["literals"] || {}).each { |label, value| args.push("--literal", "#{label}=#{value}") }
    out, code = wrangle(*args, timeout: 240, env:)
    reply = json(out) || {}
    value = reply["value"] || {}
    { "exit" => code, "stopped" => value["status"] || reply["class"], "actions" => value["actions_taken"].to_i,
      "detail" => value["status"] || reply["error"].to_s[0, 200] }
  end

  def stepper_prompt(task, site)
    url = task["url"].to_s.start_with?("http") ? task["url"] : "#{site}#{task["url"]}"
    where = if task["surface"] == "safari"
              # The VM has one display; on a Mac with two, the second keeps the task off the user's screen.
              "Use the safari tool. Open #{url} (display #{vm ? 0 : 1}, side full) first."
            else
              "The #{task["app"]} window is already open and focused. Use the desktop tool: attach with " \
                "app \"#{task["app"]}\" (no window_id) and step through it by ref. Attach and every act reply " \
                "already list the window's current actions: act straight from them and do not observe again " \
                "unless a reply is missing what you need. Use screenshot only if labels are unclear." \
                "#{" #{Array(task["allow"]).join(", ")} is pre-approved for this task." if task["allow"]}"
            end
    prompt = <<~PROMPT
      You are being benchmarked on one computer-use task. Work only through the tools you have.
      #{where}
      Task: #{task["goal"]}
      Rules: do not ask questions; never send messages or change settings beyond the task; if the task
      authorises confirming a dialog, you may. #{task["keep_open"] ? "Leave the session open when you stop" : "Close the session when done"}. Then reply with one final
      line starting "ANSWER:" giving the answer if the task asks a question, or "ANSWER: done" otherwise.
    PROMPT
    prompt += ASSIST_PROMPT if task["assisted"]
    task["attempt"] ? prompt + learning_prompt(task) : prompt
  end

  # The stepper's JSON event stream, kept so a long run can be scored and audited afterwards.
  def save_transcript(task, out)
    dir = File.join(ROOT, "bench", "results", "transcripts")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "#{task.fetch("id")}-#{Time.now.strftime("%Y%m%d-%H%M%S")}.jsonl"), whole_events(out))
  end

  # pi writes each message, screenshots included, once in message_end and again in these: a one-minute task
  # took 150 MB. A tool's result, with its isError, has a message_end of its own.
  REPEATS = %w[message_start message_update tool_execution_update tool_execution_end turn_end agent_end].freeze
  REPEATED = /\A\{"type":"(?:#{REPEATS.join("|")})"/

  def whole_events(out) = out.lines.grep_v(REPEATED).join

  def stepper_env(task, no_text)
    env = no_text ? { "WRANGLE_DESKTOP_NO_TEXT" => "1" } : {}
    env = env.merge("WRANGLE_BIN" => VM_WRANGLE, "WRANGLE_VM" => vm, "WRANGLE_DRAG" => "1") if vm
    env = env.merge("WRANGLE_PINNED_SESSIONS" => Array(task["pin"]).join(",")) if task["pin"]
    env = env.merge("WRANGLE_PREAPPROVE" => Array(task["allow"]).join(",")) if task["allow"]
    env.merge(task["env"] || {})
  end

  # openai-codex/MODEL:fast runs on the priority tier through pi-boehsline's codex-fast extension,
  # which the bench must load by hand because it runs pi with --no-extensions.
  CODEX_FAST_EXTENSION = ENV.fetch(
    "WRANGLE_CODEX_FAST_EXTENSION",
    File.expand_path("~/Code/github.com/ericboehs/pi-boehsline/extensions/codex-fast/index.ts")
  )

  def fast_model(model)
    return [model, [], {}] unless model.end_with?(":fast")

    base = model.delete_suffix(":fast")
    raise ArgumentError, ":fast needs an openai-codex/ model" unless base.start_with?("openai-codex/")
    raise ArgumentError, "codex-fast extension not found at #{CODEX_FAST_EXTENSION}" unless
      File.exist?(CODEX_FAST_EXTENSION)

    [base, ["-e", CODEX_FAST_EXTENSION], { "PI_CODEX_FAST" => "1" }]
  end

  # The env var each API provider's key lives in. pi reads the key from its environment, which a
  # login shell fills from fnox; a bench started from a non-login shell (a background job, a
  # subagent) has none, and every run failed at rule 0. So when the key is missing, pi runs under
  # `fnox exec`, which hands the key to pi alone.
  PROVIDER_KEYS = { "baseten" => "BASETEN_API_KEY", "fireworks-nexus" => "FIREWORKS_API_KEY",
                    "anthropic" => "ANTHROPIC_API_KEY", "openai" => "OPENAI_API_KEY", "xai" => "XAI_API_KEY",
                    "opencode-go" => "OPENCODE_API_KEY" }.freeze

  def pi_command(model, env: ENV, fnox: fnox_available?)
    key = PROVIDER_KEYS[model.to_s.split("/").first]
    return ["pi"] if key.nil? || !env[key].to_s.empty? || !fnox

    %w[fnox exec -- pi]
  end

  def fnox_available?
    system("command -v fnox >/dev/null 2>&1")
  end

  def stepper_hud(task, model, clock, agent: StepperHud::DEFAULT_AGENT)
    StepperHud.new(machine: vm, task: task.fetch("title", task["id"]), model:, notes: task["hud"] || [],
                   clock:, attempt: task["attempt"], total: task["total"], agent:)
  end

  # A recorded VM run fills the screen and shows the live panel.
  def stepper_pi(task, site, model, no_text, record)
    # --no-session: a benchmark task is not a conversation anyone will come back to.
    model, fast_args, fast_env = fast_model(model)
    env = stepper_env(task, no_text).merge(fast_env)
    # A staged task (rule_limit) ends when one stage outlasts its limit, scored where it stopped.
    clock = RuleClock.new(task["rule_limit"])
    hud = record && vm ? stepper_hud(task, model, clock) : nil
    stop = -> { "Rule #{clock.rule} passed its #{clock.limit}s limit" if clock.expired? }
    out, code = sh(*pi_command(model), "-p", "--mode", "json", "--no-session", "--no-extensions", "--no-mcp",
                   "-e", File.join(ROOT, "extensions", "safari.ts"), "-e", File.join(ROOT, "extensions", "desktop.ts"),
                   "-e", File.join(ROOT, "extensions", "youtube.ts"),
                   *fast_args, "--tools", "safari,desktop,youtube", "--model", model, stepper_prompt(task, site),
                   timeout: [task.fetch("timeout", 420), @task_timeout].compact.min, env:, stop:,
                   on_line: lambda { |line|
                     # Reading earlier rules in TextEdit is not progress in this game.
                     if task["attempt"] && line.match?(/"toolName"\s*:\s*"desktop"/) && line.include?("message_end")
                       next
                     end

                     clock.line(line)
                     hud&.line(line)
                   })
    hud&.finish(stepper_outcome(clock, code))
    [out, code]
  end

  def stepper_outcome(clock, code)
    return "stopped: rule #{clock.rule} over #{clock.limit / 60} min" if clock.expired?

    code.to_i.zero? ? "done" : "stopped (exit #{code})"
  end

  # Env for a stepper-vnc run: the pi process and the vnc tool stay on this Mac and talk to the
  # guest's Screen Sharing; the grounder and detector variables pass through from the bench.
  VNC_PASSTHROUGH = %w[
    WRANGLE_VNC_GROUNDER WRANGLE_VNC_GROUNDER_MODEL WRANGLE_VNC_GROUNDER_KEY WRANGLE_VNC_GROUNDER_WIDTH
    WRANGLE_VNC_GROUNDER_ESCALATE WRANGLE_VNC_GROUNDER_ESCALATE_MODEL WRANGLE_VNC_GROUNDER_ESCALATE_KEY
    WRANGLE_VNC_GROUNDER_ESCALATE_WIDTH WRANGLE_VNC_GROUNDER_CLOSEUP WRANGLE_VNC_DETECTOR
    WRANGLE_VNC_DETECTOR_WEIGHTS
    WRANGLE_VNC_DETECTOR_IDLE WRANGLE_VNC_INPUT_DELAY WRANGLE_VNC_TIMING WRANGLE_VNC_CLIPBOARD_CMD
  ].freeze

  def vnc_env(task, no_text)
    return omarchy_vnc_env(task) if omarchy?

    endpoint = sh("tart", "ip", vm).first.to_s.strip
    env = {
      "WRANGLE_VNC" => "#{endpoint}:5900",
      "WRANGLE_VNC_USERNAME" => "admin",
      "WRANGLE_VNC_PASSWORD_FILE" => File.expand_path("~/.wrangle/vnc/tart-bench.pass")
    }
    env["WRANGLE_DESKTOP_NO_TEXT"] = "1" if no_text
    VNC_PASSTHROUGH.each { |key| env[key] = ENV[key] if ENV[key] }
    # macOS Screen Sharing ignores RFB cut text; pbcopy over tart exec sets the guest clipboard.
    # LANG makes pbcopy read stdin as UTF-8 (without it the guest decodes it as MacRoman).
    env["WRANGLE_VNC_CLIPBOARD_CMD"] ||= "tart exec -i #{vm} env LANG=en_US.UTF-8 pbcopy"
    env.merge(task["env"] || {})
  end

  def omarchy_vnc_env(task)
    passed = VNC_PASSTHROUGH.to_h { |key| [key, ENV.fetch(key, nil)] }.compact
    # The guest's own settings win: a clipboard command left over from a Tart run would set the wrong VM's.
    passed.merge(omarchy.vnc_env, task["env"] || {})
  end

  def vnc_session_stop(env)
    out, code = sh(*WRANGLE, "vnc", "session", "stop", env:, timeout: 60)
    warn "stepper-vnc: vnc session stop failed: #{out.strip[0, 200]}" unless code.zero?
  end

  # The task page is opened by the bench in the guest's Safari under the "pi" session, so the
  # existing password-game check reads it the same way it reads a Safari-driver run.
  def open_vnc_task(task, site)
    url = task["url"].to_s.start_with?("http") ? task["url"] : "#{site}#{task["url"]}"
    backend = omarchy? ? ["--backend", "cdp", "--cdp", OmarchyGuest::CDP] : []
    out, code = wrangle("open", url, *backend, "--session", "pi", "--settle", "2", timeout: 60)
    warn "stepper-vnc: open failed: #{out.strip[0, 200]}" unless code.zero?
  end

  # Safari keeps page zoom between runs, and a VNC agent may zoom to read small text (run 4 zoomed
  # the Password Game to about 200% to read its CAPTCHA). Each run starts at actual size.
  def reset_vnc_zoom(env)
    out, code = sh(*WRANGLE, "vnc", "key", omarchy? ? "ctrl+0" : "cmd+0", env:, timeout: 60)
    warn "stepper-vnc: zoom reset failed: #{out.strip[0, 200]}" unless code.zero?
  end

  MAC_VNC_NOTES = <<~NOTES
    The task page is already open in Safari on the remote macOS screen.
    Over VNC, a "session" or "side" in the task means this: do any lookup the task allows in a NEW Safari
    window (key cmd+n first, then cmd+l in that new window), and close it with cmd+w once you have the
    fact. Never press cmd+l, cmd+w or cmd+r while the game window is in front: that navigates, closes or
    reloads the game and loses all progress. Apps the task names (such as Clock) open through Spotlight
    (cmd+space).
  NOTES

  def stepper_vnc_prompt(task, site)
    url = task["url"].to_s.start_with?("http") ? task["url"] : "#{site}#{task["url"]}"
    prompt = <<~PROMPT
      You are being benchmarked on one computer-use task. Work only through the tools you have.
      #{(omarchy? ? omarchy.prompt_notes : MAC_VNC_NOTES).strip}
      The page is #{url}. Use only the vnc tool to play it: observe the screen first, then act on refs from
      the latest reply with click, type, key, scroll, drag or ground. The safari, desktop and youtube tools
      are not available in this run.
      Task: #{task["goal"]}
      Rules: do not ask questions; never send messages or change settings beyond the task; if the task
      authorises confirming a dialog, you may. #{task["keep_open"] ? "Leave the session open when you stop" : "Close the session when done"}. Then reply with one final
      line starting "ANSWER:" giving the answer if the task asks a question, or "ANSWER: done" otherwise.
    PROMPT
    prompt += ASSIST_PROMPT if task["assisted"]
    task["attempt"] ? prompt + learning_prompt(task) : prompt
  end

  def stepper_vnc_pi(task, site, model, no_text, record)
    model, fast_args, fast_env = fast_model(model)
    env = vnc_env(task, no_text).merge(fast_env)
    open_vnc_task(task, site)
    reset_vnc_zoom(env)
    clock = RuleClock.new(task["rule_limit"])
    hud = record && vm ? stepper_hud(task, model, clock, agent: "pi · vnc tool") : nil
    stop = -> { "Rule #{clock.rule} passed its #{clock.limit}s limit" if clock.expired? }
    out, code = sh(*pi_command(model), "-p", "--mode", "json", "--no-session", "--no-extensions", "--no-mcp",
                   "-e", File.join(ROOT, "extensions", "vnc.ts"),
                   *fast_args, "--tools", "vnc", "--model", model, stepper_vnc_prompt(task, site),
                   timeout: [task.fetch("timeout", 420), @task_timeout].compact.min, env:, stop:,
                   on_line: lambda { |line|
                     clock.line(line)
                     hud&.line(line)
                   })
    hud&.finish(stepper_outcome(clock, code))
    [out, code]
  ensure
    vnc_session_stop(env) if env
  end

  def stepper_events(out)
    out.lines.filter_map do |line|
      JSON.parse(line)
    rescue StandardError
      nil
    end
  end

  def stepper_summary(out, code)
    events = stepper_events(out)
    calls = events.select { _1["type"] == "tool_execution_start" }
    replies = events.select { |event| event["type"] == "message_end" && event.dig("message", "role") == "assistant" }
    texts = replies.flat_map do |event|
      Array(event.dig("message", "content")).select { |part| part["type"] == "text" }.map { |part| part["text"] }
    end
    final = texts.join("\n")
    answer = final[/ANSWER:\s*(.+)$/, 1] || final.strip.lines.last.to_s
    acts = calls.count { |call| call.dig("args", "action") == "act" }
    assisted = assisted_rules(events, final)
    [{ "exit" => code, "answer" => answer.strip, "tool_calls" => calls.length, "actions" => acts,
       "detail" => (code.zero? ? "answered #{answer.strip[0, 60].inspect}" : out[-300..]),
       "assisted" => (assisted if assisted.any?) }.compact, calls, events]
  end

  def run_stepper(task, site, model, no_text: false, record: false)
    out, code = stepper_pi(task, site, model, no_text, record)
    save_transcript(task, out)
    row, = stepper_summary(out, code)
    row
  ensure
    # A keep_open task is scored from the live page, so its session closes after the check.
    wrangle("close", "--session", "pi") unless task["keep_open"]
    wrangle("close", "--session", "pi-desktop")
  end

  def run_stepper_vnc(task, site, model, no_text: false, record: false)
    out, code = stepper_vnc_pi(task, site, model, no_text, record)
    save_transcript(task, out)
    row, calls, events = stepper_summary(out, code)
    actions = calls.map { _1.dig("args", "action") }.compact.tally
    ground = calls.count { _1.dig("args", "action") == "ground" }
    escalations = events.count do |event|
      next false unless event["type"] == "message_end" && event.dig("message", "role") != "assistant"

      content = event.dig("message", "content")
      text = content.is_a?(Array) ? content.filter_map { _1["text"] }.join(" ") : content.to_s
      text.match?(/\bescalated:/)
    end
    row.merge("vnc_actions" => actions, "ground_calls" => ground, "ground_escalations" => escalations)
  ensure
    wrangle("close", "--session", "pi") unless task["keep_open"]
  end

  # --- main ------------------------------------------------------------------------------------

  # A locked screen refuses every desktop action, and a run that carries on through it records
  # failures that say nothing about the runner. So the run waits instead.
  def screen_locked?
    out, = sh("/usr/sbin/ioreg", "-n", "Root", "-d1", "-a")
    out[%r{<key>IOConsoleLocked</key>\s*<(true|false)/>}, 1] == "true"
  end

  def unlocked_within?(limit: 600)
    # A VM has its own screen, which never locks; this Mac's lock does not matter to it.
    return true if vm || !screen_locked?

    warn "Screen is locked; waiting up to #{limit}s for it to unlock..."
    deadline = Time.now + limit
    sleep 5 while screen_locked? && Time.now < deadline
    !screen_locked?
  end

  # A task that never ran: it counts as not passed, and says why so nobody reads it as a failure.
  def skipped(task, why)
    puts "#{format("%<mark>-4s %<id>-26s", mark: "SKIP", id: task["id"])}  #{why}"
    { "id" => task["id"], "surface" => task["surface"], "app" => task["app"], "passed" => false,
      "check" => why, "seconds" => 0, "setup_failed" => true }
  end

  def run_task(task, site, options)
    # jev, jev-vision, openai, openai-vision; a "hybrid-" prefix adds a planner (WRANGLE_BENCH_PLANNER,
    # default openai) that plans legs and rescues the fast decider when it stalls.
    hybrid = options[:runner].start_with?("hybrid-")
    provider, vision = options[:runner].delete_prefix("hybrid-").split("-", 2)
    if %w[jev openai].include?(provider)
      planner = ENV.fetch("WRANGLE_BENCH_PLANNER", "openai") if hybrid
      return run_jev(task, site, vision: vision == "vision", provider:, planner:)
    end

    return run_stepper_vnc(task, site, options[:model], no_text: options[:no_text], record: options[:record]) if
      options[:runner] == "stepper-vnc"

    run_stepper(task, site, options[:model], no_text: options[:no_text], record: options[:record])
  end

  def main(argv)
    options = { runner: "jev", model: "anthropic/claude-sonnet-5", only: nil, skip: [] }
    OptionParser.new do |parser|
      parser.on("--runner NAME") { options[:runner] = _1 }
      parser.on("--model MODEL") { options[:model] = _1 }
      parser.on("--only IDS") { options[:only] = _1.split(",") }
      parser.on("--skip-surface S") { options[:skip] << _1 }
      parser.on("--output PATH") { options[:output] = _1 }
      parser.on("--learn N", Integer, "repeat each VM stepper task with TextEdit notes (implies --assisted)") do |count|
        options[:learn] = count
      end
      parser.on("--assisted", "after five tries or three minutes on one rule, allow looking that rule up") do
        options[:assisted] = true
      end
      parser.on("--no-text") { options[:no_text] = true }
      parser.on("--keep-skills", "use saved skills instead of a fresh temporary store") do
        options[:keep_skills] = true
      end
      parser.on("--task-timeout S", Integer, "cap each stepper task at S seconds") { options[:task_timeout] = _1 }
      parser.on("--record", "record the VM screen (pointer, click ripples, key captions) per task to results/videos") do
        options[:record] = true
        ENV["WRANGLE_VM_SHOW_POINTER"] = "1"
        ENV["WRANGLE_POINTER_WAIT"] = "1"
      end
      parser.on("--suite NAME", "run bench/osworld/NAME.json: quick (default) or candidates") do |name|
        options[:suite] = name
      end
      parser.on("--model-name NAME", "--record: what the film calls the model") { options[:model_name] = _1 }
      parser.on("--tools LIST", "suite: vnc (default) or vnc,atspi") { options[:tools] = _1 }
      parser.on("--repeat N", Integer, "suite: run every task N times") { options[:repeat] = _1 }
      parser.on("--against FILES", Array, "compare with these reports, not the last run") { options[:against] = _1 }
      parser.on("--compare FILES", Array, "only compare these reports with --against") { options[:compare] = _1 }
      parser.on("--vm NAME", "run wrangle inside this Tart VM (pi and models stay here)") { ENV["WRANGLE_VM"] = _1 }
    end.parse!(argv)
    return print_comparison(options) if options[:compare]
    return run_quick(options) if options[:suite]

    if options[:learn] && !(options[:learn].positive? && options[:runner] == "stepper" && vm)
      raise OptionParser::InvalidArgument, "--learn needs a positive count, --runner stepper and --vm"
    end
    raise OptionParser::InvalidArgument, "--runner stepper-vnc needs --vm" if
      options[:runner] == "stepper-vnc" && !vm && !omarchy?

    check_omarchy_options(options) if omarchy?

    with_run_skills(keep: options[:keep_skills]) { run_suite(options) }
  end

  def run_quick(options)
    ENV["WRANGLE_VM"] ||= OmarchyGuest::NAME
    raise OptionParser::InvalidArgument, "--suite #{options[:suite]} runs on --vm #{OmarchyGuest::NAME}" unless omarchy?
    raise OptionParser::InvalidArgument, "--repeat needs a positive count" unless options.fetch(:repeat, 1).positive?

    omarchy.check_tunnels!
    QuickSuite.new(self, options).run
  end

  def print_comparison(options)
    raise OptionParser::InvalidArgument, "--compare needs --against" unless options[:against]

    puts Comparison.new(Comparison.load(options[:compare]), Comparison.load(options[:against])).lines
  end

  # Any other runner or a desktop task would drive this Mac, since the Omarchy guest has no Tart VM.
  def check_omarchy_options(options)
    raise OptionParser::InvalidArgument, "--vm #{OmarchyGuest::NAME} needs --runner stepper-vnc" unless
      options[:runner] == "stepper-vnc"
    raise OptionParser::InvalidArgument, "--vm #{OmarchyGuest::NAME} runs only --only password-game" unless
      options[:only] == ["password-game"]

    omarchy.check_tunnels!
  end

  def run_suite(options)
    @scores = {}

    spec = JSON.parse(File.read(File.join(__dir__, "tasks.json")))
    tasks = spec["tasks"].reject { options[:skip].include?(_1["surface"]) }
    tasks = tasks.select { options[:only].include?(_1["id"]) } if options[:only]
    # Long, open-ended tasks (the Password Game) run only when named.
    tasks = tasks.reject { _1["optional"] } unless options[:only]
    site = "http://127.0.0.1:#{PORT}"
    stamp = Time.now.strftime("%Y%m%d-%H%M%S")
    results_dir = File.join(__dir__, "results")
    FileUtils.mkdir_p(results_dir)
    # A locked or sleeping screen stops desktop actions, so the display stays awake for the run. -u counts
    # as user activity, which also holds off the screen saver and the lock that follows it.
    awake = spawn("/usr/bin/caffeinate", "-disu", "-t", "14400", "-w", Process.pid.to_s, out: File::NULL, err: File::NULL)
    Process.detach(awake)
    # caffeinate keeps the display on but not the screen saver away; this resets the idle count.
    nudge = spawn(*Wrangle::SwiftTool.command(File.join(__dir__, "awake.swift")), Process.pid.to_s,
                  out: File::NULL, err: File::NULL)
    Process.detach(nudge)
    server_log = File.join(Dir.tmpdir, "wrangle-bench-#{stamp}.jsonl")
    @task_timeout = options[:task_timeout]
    server = start_site(server_log)
    start_overlay
    start_relay(options)
    sleep 0.5

    results = tasks.map do |task|
      clear_site_log(server_log)
      next skipped(task, "screen locked") if task["surface"] == "desktop" && !unlocked_within?
      next skipped(task, "not available in the VM") if vm_unsupported?(task)
      next skipped(task, "setup failed") if prepare(task) == false

      run_row(task, site, options, server_log)
    end
    teardown_notes if tasks.any? { _1["fixture"] == "notes" }

    passed = results.count { _1["passed"] }
    revision = sh("git", "-C", ROOT, "rev-parse", "--short", "HEAD").first.strip
    model = { "jev" => "jev-latest", "openai" => "gpt-6-luna" }
            .fetch(options[:runner].delete_prefix("hybrid-").split("-").first, options[:model])
    report = { "runner" => options[:runner], "model" => model, "guest" => ENV.fetch("WRANGLE_VM", nil),
               "at" => Time.now.utc.iso8601, "wrangle_revision" => revision,
               "passed" => passed, "total" => results.length, "results" => results }
    path = options[:output] || File.join(results_dir, "#{options[:runner]}-#{stamp}.json")
    File.write(path, JSON.pretty_generate(report))
    puts "#{passed}/#{results.length} passed → #{path}"
  ensure
    stop_site(server)
    stop_overlay
    @relay&.stop
  end
end

require "time"
Bench.main(ARGV) if $PROGRAM_NAME == __FILE__
