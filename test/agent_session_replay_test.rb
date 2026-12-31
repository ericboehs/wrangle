# frozen_string_literal: true

require "test_helper"
require "open3"
require "timeout"

class AgentSessionReplayTest < Minitest::Test
  def setup
    super
    skip "macOS only" unless Wrangle::VoiceCommand.mac?
    @dir = Dir.mktmpdir
    home = File.join(@dir, "home")
    @tool = Wrangle::VncTool.binary_path(cache: File.join(home, "bin"))
    FileUtils.mkdir_p(File.dirname(@tool))
    write_tool
    @fake = File.join(@dir, "fake pi")
    write_pi
    @env = { "WRANGLE_PI" => @fake, "WRANGLE_HOME" => home, "WRANGLE_TEST_DIR" => @dir }
    front("Safari", "com.apple.Safari")
    site("github.com")
  end

  def teardown
    FileUtils.remove_entry(@dir) if @dir
    super
  end

  TOOL_SCRIPT = <<~'RUBY'
    require 'json'
    dir = ENV.fetch('WRANGLE_TEST_DIR')
    args = ARGV
    File.open(File.join(dir, 'args_log'), 'a') { |file| file.puts(JSON.generate(args)) }
    if args == ['this-mac', '--keep-pointer']
      $stdout.puts 'ready'
      $stdout.flush
      $stdin.read
      exit 0
    end
    if args == ['this-mac', '--front-name']
      sleep 1.2 if File.exist?(File.join(dir, 'slow_front'))
      print File.exist?(File.join(dir, 'front')) ? File.read(File.join(dir, 'front')) : "Safari\ncom.apple.Safari\n"
      exit 0
    end
    if args == ['this-mac', '--browser-name']
      print "Safari\ncom.apple.Safari\n"
      exit 0
    end
    if args == ['this-mac', '--front-site']
      sleep 8 if File.exist?(File.join(dir, 'slow_site'))
      print File.exist?(File.join(dir, 'site')) ? File.read(File.join(dir, 'site')) : ''
      exit 0
    end
    if args.include?('--batch') || args.include?('--check-only')
      batch = args.include?('--batch') ? JSON.parse(args[args.index('--batch') + 1]) : nil
      entry = args.include?('--check-only') ? { 'check_only' => true, 'batch' => batch } : { 'batch' => batch }
      File.open(File.join(dir, 'tool_log'), 'a') { |file| file.puts(JSON.generate(entry)) }
      exit 0 if args.include?('--check-only')
      path = File.join(dir, 'responses.json')
      list = File.exist?(path) ? JSON.parse(File.read(path)) : []
      resp = list.shift || { 'code' => 0, 'out' => "ok\n", 'err' => '' }
      File.write(path, JSON.generate(list))
      sleep resp['sleep'] if resp['sleep']
      out = resp['out'].to_s
      if args.include?('--tell-site') && (resp['code'] || 0).zero?
        site = File.exist?(File.join(dir, 'site')) ? File.read(File.join(dir, 'site')).strip : ''
        out = "site \#{site}\n\#{out}"
      end
      $stdout.print(out)
      $stderr.print(resp['err'].to_s)
      exit(resp['code'] || 0)
    end
    exit 9
  RUBY

  PI_SCRIPT = <<~'RUBY'
    require 'json'
    $stdout.sync = true
    dir = ENV.fetch('WRANGLE_TEST_DIR')
    File.open(File.join(dir, 'pi_starts'), 'a') { |file| file.puts(Process.pid) }
    log = File.join(dir, 'pi_log')
    while (line = $stdin.gets)
      msg = JSON.parse(line)
      File.open(log, 'a') { |file| file.puts(JSON.generate(msg)) }
      case msg['type']
      when 'set_model'
        puts JSON.generate(type: 'response', id: msg['id'], success: true, data: {provider: msg['provider'], id: msg['modelId']})
      when 'prompt'
        text = msg['message'].to_s
        if text.include?('Saved task name:')
          puts JSON.generate(type: 'extension_ui_request', id: 'p1', method: 'input', title: 'wrangle-tool',
                             placeholder: JSON.generate(['act', 'open https://github.com/settings/billing']))
          resp = $stdin.gets
          File.open(log, 'a') { |file| file.puts(JSON.generate('type' => 'tool_response', 'raw' => resp)) }
          reply = 'Done by agent'
          reply += ' after abort' if File.exist?(File.join(dir, 'abort_settled'))
        elsif text.include?('AGENT_STEP_TEST')
          puts JSON.generate(type: 'extension_ui_request', id: 'p2', method: 'input', title: 'wrangle-tool',
                             placeholder: JSON.generate(['act', 'open Notes']))
          resp = $stdin.gets
          File.open(log, 'a') { |file| file.puts(JSON.generate('type' => 'tool_response', 'raw' => resp)) }
          reply = 'Did it'
        else
          reply = "Did #{text}"
        end
        puts JSON.generate(type: 'message_end',
                           message: { role: 'assistant', stopReason: 'stop',
                                      content: [{ type: 'text', text: reply }] })
        puts JSON.generate(type: 'agent_settled', aborted: false)
        if !text.include?('Saved task name:') && File.exist?(File.join(dir, 'running'))
          puts JSON.generate(type: 'agent_start')
        end
      when 'abort'
        if File.exist?(File.join(dir, 'late_abort'))
          sleep 0.3
          puts JSON.generate(type: 'tool_execution_start', toolName: 'act', args: { request: 'late' })
          puts JSON.generate(type: 'message_end',
                             message: { role: 'assistant', stopReason: 'stop',
                                        content: [{ type: 'text', text: 'Late message' }] })
          File.write(File.join(dir, 'abort_settled'), '')
          puts JSON.generate(type: 'agent_settled', aborted: true)
        elsif File.exist?(File.join(dir, 'no_settle_abort'))
          next
        else
          puts JSON.generate(type: 'agent_settled', aborted: true)
        end
      when 'clear_queue'
        next unless File.exist?(File.join(dir, 'stray'))
        puts JSON.generate(type: 'extension_ui_request', id: 'stray1', method: 'input', title: 'wrangle-tool',
                           placeholder: JSON.generate(['act', 'open https://example.org']))
        puts JSON.generate(type: 'message_end',
                           message: { role: 'assistant', stopReason: 'stop',
                                      content: [{ type: 'text', text: 'Stray message' }] })
        puts JSON.generate(type: 'agent_settled', aborted: false)
      end
    end
  RUBY

  def write_tool
    File.write(@tool, "#!#{RbConfig.ruby}\n" + TOOL_SCRIPT)
    File.chmod(0o700, @tool)
  end

  def write_pi
    File.write(@fake, "#!#{RbConfig.ruby}\n" + PI_SCRIPT)
    File.chmod(0o700, @fake)
  end

  def front(name, bundle) = File.write(File.join(@dir, "front"), "#{name}\n#{bundle}\n")
  def site(host) = File.write(File.join(@dir, "site"), host.to_s)
  def responses(list) = File.write(File.join(@dir, "responses.json"), JSON.generate(list))

  def tool_log
    File.exist?(File.join(@dir, "tool_log")) ? File.readlines(File.join(@dir, "tool_log")).map { JSON.parse(_1) } : []
  end

  def pi_log
    File.exist?(File.join(@dir, "pi_log")) ? File.readlines(File.join(@dir, "pi_log")).map { JSON.parse(_1) } : []
  end

  def args_log
    File.exist?(File.join(@dir, "args_log")) ? File.readlines(File.join(@dir, "args_log")).map { JSON.parse(_1) } : []
  end

  def pi_starts = File.exist?(File.join(@dir, "pi_starts")) ? File.readlines(File.join(@dir, "pi_starts")).size : 0

  def entry(step, app: "Safari", bundle: "com.apple.Safari", site: "github.com")
    { "step" => step, "app" => app, "bundle" => bundle, "site" => site }
  end

  def routine(steps, app: "Safari", bundle: "com.apple.Safari", site: "github.com", name: "go to billing")
    { "name" => name, "request" => "Open billing", "steps" => steps,
      "end" => { "app" => app, "bundle" => bundle, "site" => site } }
  end

  def with_session
    Open3.popen3(@env, RbConfig.ruby, Wrangle::AgentCommand::EXE, "agent", "--session") do |input, output, err, child|
      Timeout.timeout(20) { yield input, output, err, child }
    ensure
      input.close unless input.closed?
      Timeout.timeout(10) { child.value }
    end
  end

  def read_line(output)
    Timeout.timeout(15) do
      line = output.gets or raise "session ended"
      JSON.parse(line)
    end
  end

  def collect(output, &stop)
    lines = []
    loop do
      line = read_line(output)
      lines << line
      break if stop.call(line)
    end
    lines
  end

  def send_line(input, line)
    input.puts(JSON.generate(line))
    input.flush
  end

  def test_a_replay_runs_without_pi_and_its_granted_address_does_not_ask
    responses([{ "code" => 0, "out" => "ok\n" }])
    data = { "type" => "replay", "id" => 7, "name" => "go to billing", "app" => "Safari",
             "routine" => routine([entry({ "action" => "open", "url" => "https://github.com/settings/billing" },
                                         site: "")]) }
    with_session do |input, output, _, _|
      send_line(input, data)
      lines = collect(output) { %w[done failed].include?(_1["type"]) }
      step = lines.find { _1["type"] == "step" }
      assert_equal "Replay: Open https://github.com/settings/billing", step["text"]
      done = lines.last
      assert_equal "done", done["type"], done.inspect
      assert_equal 7, done["request"]
      assert_equal true, done["replayed"]
      assert_equal "Done.", done["text"]
      assert_equal(["https://github.com/settings/billing"], done["ran"].map { _1.dig("step", "url") })
      assert_equal({ "app" => "Safari", "bundle" => "com.apple.Safari", "site" => "github.com" }, done["end"])
      refute(lines.any? { _1["type"] == "ask" })
    end
    assert_empty pi_log
    assert_equal 0, pi_starts
    assert_equal(["https://github.com/settings/billing"], tool_log.last["batch"].map { _1["url"] })
  end

  def notes_send_routine
    routine([entry({ "action" => "open", "app" => "Notes" }, app: "Notes", bundle: "com.apple.Notes", site: ""),
             entry({ "action" => "click", "says" => "Send", "wait" => 0.2 }, app: "Notes",
                                                                             bundle: "com.apple.Notes", site: ""),
             entry({ "action" => "click", "says" => "Delete", "wait" => 0.2 }, app: "Notes",
                                                                               bundle: "com.apple.Notes", site: "")],
            app: "Notes", bundle: "com.apple.Notes", site: "")
  end

  def test_a_risky_label_asks_every_time_and_a_yes_does_not_cover_the_next_step
    front("Notes", "com.apple.Notes")
    site("")
    responses(Array.new(6) { { "code" => 0, "out" => "ok\n" } })
    data = { "type" => "replay", "id" => 8, "name" => "go to billing", "app" => "Notes",
             "routine" => notes_send_routine }
    with_session do |input, output, _, _|
      send_line(input, data)
      first = collect(output) { _1["type"] == "ask" }.last
      assert_match(/Send/, first["detail"])
      send_line(input, { "type" => "answer", "id" => first["id"], "yes" => true })
      second = collect(output) { _1["type"] == "ask" }.last
      refute_equal first["id"], second["id"]
      assert_match(/Delete/, second["detail"], second.inspect)
      send_line(input, { "type" => "answer", "id" => second["id"], "yes" => true })
      done = collect(output) { %w[done failed].include?(_1["type"]) }.last
      assert_equal "done", done["type"]
      assert_equal 3, done["ran"].size

      send_line(input, data.merge("id" => 13))
      again = collect(output) { _1["type"] == "ask" }.last
      assert_match(/Send/, again["detail"])
      send_line(input, { "type" => "answer", "id" => again["id"], "yes" => false })
      failed = collect(output) { %w[failed done].include?(_1["type"]) }.last
      assert_equal "failed", failed["type"]
      assert_match(/said no/, failed["text"])
    end
  end

  def test_a_stop_during_a_replay_question_ends_it_and_never_hands_over
    front("Notes", "com.apple.Notes")
    site("")
    responses(Array.new(2) { { "code" => 0, "out" => "ok\n" } })
    steps = [entry({ "action" => "open", "app" => "Notes" }, app: "Notes", bundle: "com.apple.Notes", site: ""),
             entry({ "action" => "click", "says" => "Send", "wait" => 0.2 }, app: "Notes",
                                                                             bundle: "com.apple.Notes", site: "")]
    data = { "type" => "replay", "id" => 14, "name" => "go to billing", "app" => "Notes",
             "routine" => routine(steps, app: "Notes", bundle: "com.apple.Notes", site: "") }
    with_session do |input, output, _, _|
      send_line(input, data)
      collect(output) { _1["type"] == "ask" }
      send_line(input, { "type" => "stop" })
      failed = collect(output) { %w[failed done].include?(_1["type"]) }.last
      assert_equal "failed", failed["type"]
      assert_equal "Stopped", failed["text"]
    end
    assert_empty(pi_log.select { _1["type"] == "prompt" })
    assert_equal(1, tool_log.count { !_1["check_only"] })
  end

  def test_takeover_gives_pi_the_saved_data_and_granted_is_gone
    responses([{ "code" => 5, "out" => "", "err" => "a menu or prompt is open; nothing was chosen\n" }])
    data = { "type" => "replay", "id" => 9, "name" => "go to billing", "app" => "Safari",
             "routine" => routine([entry({ "action" => "open", "url" => "https://github.com/settings/billing" },
                                         site: "")]) }
    with_session do |input, output, _, _|
      send_line(input, data)
      lines = collect(output) { %w[done failed].include?(_1["type"]) }
      assert(lines.any? { _1["type"] == "step" && _1["text"] == "The way has changed, so the agent goes on" })
      done = lines.last
      assert_equal "done", done["type"], done.inspect
      assert_equal true, done["repaired"]
      assert_equal "Done by agent", done["text"]
    end
    prompts = pi_log.select { _1["type"] == "prompt" }
    prompt = prompts.last["message"]
    assert_includes prompt, "go to billing"
    assert_includes prompt, "Open billing"
    assert_includes prompt, "do not do again"
    assert_includes prompt, "https://github.com/settings/billing"
    assert_includes prompt, "did not fit"
    response = pi_log.find { _1["type"] == "tool_response" }
    answer = JSON.parse(JSON.parse(response["raw"])["value"])
    assert_equal 4, answer["code"]
    assert_includes answer.dig("pending", "detail"), "did not name github.com"
  end

  def test_routes_saved_request_and_remaining_steps_before_repair
    rules = [{ words: ["orchid"], model: "sample/word" }, { sites: ["example.org"], model: "sample/site" },
             { apps: ["Sample Writer"], model: "sample/app" }]
    config = JSON.generate(agent: { unknown_site: "sample/unknown", rules: })
    File.write(File.join(@env["WRANGLE_HOME"], "voice.json"), config, perm: 0o600)
    click = { "action" => "click", "says" => "Save" }
    check_repair("word", "orchid", entry(click))
    check_repair("site", "go", entry(click, site: "example.org"))
    check_repair("app", "go", entry(click, app: "Sample Writer", bundle: "demo.writer", site: ""))
    check_repair("site", "go", entry({ "action" => "open", "url" => "https://example.org/path" }, site: ""))
    check_repair("word", "go", entry({ "action" => "type", "text" => "orchid" }))
  end

  def check_repair(model, request, later)
    offset = pi_log.size
    responses([{ "code" => 8, "err" => "private page output" }])
    steps = [entry({ "action" => "click", "says" => "Blue" }), later]
    with_session do |input, output, _, _|
      send_line(input, { type: "replay", id: 1, name: "sample", app: "Safari",
                         routine: routine(steps).merge("request" => request) })
      collect(output) { %w[done failed].include?(_1["type"]) }
    end
    log = pi_log.drop(offset)
    assert_equal model, log.take_while { _1["type"] != "prompt" }.last["modelId"]
    refute_includes log.find { _1["type"] == "prompt" }["message"], "private page output"
  end

  def test_a_correction_in_the_middle_hands_over_to_pi
    site("gitlab.com")
    responses([])
    data = { "type" => "replay", "id" => 15, "name" => "go to billing", "app" => "Safari",
             "routine" => routine([entry({ "action" => "click", "says" => "Save", "wait" => 0.2 })]) }
    with_session do |input, output, _, _|
      send_line(input, data)
      send_line(input, { "type" => "say", "text" => "no, the other one", "app" => "Safari" })
      done = collect(output) { %w[done failed].include?(_1["type"]) }.last
      assert_equal "done", done["type"], done.inspect
      assert_equal true, done["repaired"]
      assert_equal "Done by agent", done["text"]
    end
    refute(pi_log.any? { _1["type"] == "steer" })
    prompt_at = pi_log.index { _1["type"] == "prompt" && _1["message"].include?("Why the next step did not fit") }
    refute_nil prompt_at
    assert_equal "clear_queue", pi_log[prompt_at - 1]["type"]
    assert_includes pi_log[prompt_at]["message"],
                    "The user then said (spoken, may be misheard): no, the other one  Follow that first."
  end

  def test_a_stop_during_a_replay_step_ends_when_the_tool_has_gone_and_leaves_pi_alone
    responses([{ "code" => 0, "out" => "ok\n", "sleep" => 5 }])
    data = { "type" => "replay", "id" => 16, "name" => "go to billing", "app" => "Safari",
             "routine" => routine([entry({ "action" => "open", "url" => "https://github.com/settings/billing" },
                                         site: "")]) }
    with_session do |input, output, _, _|
      send_line(input, data)
      sleep 0.05 until File.exist?(File.join(@dir, "tool_log"))
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      send_line(input, { "type" => "stop" })
      failed = collect(output) { %w[failed done].include?(_1["type"]) }.last
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      assert_equal "failed", failed["type"]
      assert_equal "Stopped", failed["text"]
      assert_operator elapsed, :<, 2
      refute(pi_log.any? { %w[abort clear_queue].include?(_1["type"]) })
      send_line(input, { "type" => "request", "id" => 17, "text" => "hello", "app" => "Safari" })
      done = collect(output) { %w[done failed].include?(_1["type"]) }.last
      assert_equal "done", done["type"]
      assert_equal "Did Spoken request: hello", done["text"]
    end
    assert_equal 1, pi_starts
    refute(pi_log.any? { _1["type"] == "abort" })
  end

  def test_a_stop_is_heard_at_once_while_a_front_read_hangs_and_pi_alone_stays
    responses([{ "code" => 0, "out" => "ok\n", "sleep" => 0.2 }])
    steps = [entry({ "action" => "open", "url" => "https://github.com/settings/billing" }, site: ""),
             entry({ "action" => "click", "says" => "Save", "wait" => 0.2 })]
    data = { "type" => "replay", "id" => 18, "name" => "go to billing", "app" => "Safari",
             "routine" => routine(steps) }
    with_session do |input, output, _, _|
      send_line(input, data)
      sleep 0.02 until File.exist?(File.join(@dir, "tool_log"))
      File.write(File.join(@dir, "slow_front"), "")
      sleep 0.5
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      send_line(input, { "type" => "stop" })
      failed = collect(output) { %w[failed done].include?(_1["type"]) }.last
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      assert_equal "failed", failed["type"]
      assert_equal "Stopped", failed["text"]
      assert_operator elapsed, :<, 1
      refute(pi_log.any? { %w[abort clear_queue].include?(_1["type"]) })
      FileUtils.rm_f(File.join(@dir, "slow_front"))
      send_line(input, { "type" => "request", "id" => 19, "text" => "hello", "app" => "Safari" })
      done = collect(output) { %w[done failed].include?(_1["type"]) }.last
      assert_equal "done", done["type"]
    end
    assert_equal 1, pi_starts
    refute(pi_log.any? { _1["type"] == "abort" })
  end

  def test_request_end_does_not_read_for_an_answer_with_no_step_and_is_late_site_empty
    with_session do |input, output, _, _|
      send_line(input, { "type" => "request", "id" => 20, "text" => "hello", "app" => "Safari" })
      done = collect(output) { %w[done failed].include?(_1["type"]) }.last
      assert_equal "done", done["type"]
      refute done.key?("end")
    end
    sites = args_log.count { _1 == ["this-mac", "--front-site"] }
    assert_equal 0, sites

    File.write(File.join(@dir, "slow_site"), "")
    responses([{ "code" => 0, "out" => "ok\n" }])
    with_session do |input, output, _, _|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      send_line(input, { "type" => "request", "id" => 21, "text" => "AGENT_STEP_TEST", "app" => "Safari" })
      done = collect(output) { %w[done failed].include?(_1["type"]) }.last
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      assert_equal "done", done["type"]
      # Far less than the address takes to come, with room for a slow computer.
      assert_operator elapsed, :<, 6
      assert_equal "", done.dig("end", "site")
      assert_equal "Notes", done.dig("end", "app")
    end
  ensure
    FileUtils.rm_f(File.join(@dir, "slow_site")) if @dir
  end

  def test_a_replay_step_with_a_site_passes_require_site
    responses([{ "code" => 0, "out" => "ok\n" }])
    data = { "type" => "replay", "id" => 25, "name" => "go to billing", "app" => "Safari",
             "routine" => routine([entry({ "action" => "click", "says" => "Save", "wait" => 0.2 })]) }
    with_session do |input, output, _, _|
      send_line(input, data)
      done = collect(output) { %w[done failed].include?(_1["type"]) }.last
      assert_equal "done", done["type"], done.inspect
    end
    call = args_log.find { _1.include?("--batch") }
    assert_includes call, "--require-site"
    assert_equal "github.com", call[call.index("--require-site") + 1]
  end

  def test_a_replay_step_runs_without_a_shot
    responses([{ "code" => 0, "out" => "ok\n" }])
    data = { "type" => "replay", "id" => 22, "name" => "go to billing", "app" => "Safari",
             "routine" => routine([entry({ "action" => "open", "url" => "https://github.com/settings/billing" },
                                         site: "")]) }
    with_session do |input, output, _, _|
      send_line(input, data)
      collect(output) { %w[done failed].include?(_1["type"]) }
    end
    batch = args_log.find { _1.include?("--batch") }
    refute_nil batch
    refute_includes batch, "--shot"
  end

  def test_a_failure_after_exit_9_never_retries_and_never_reaches_pi
    responses([{ "code" => 0, "out" => "ok\n" }, { "code" => 9, "out" => "", "err" => "not confirmed\n" },
               { "code" => 0, "out" => "ok\n" }])
    data = { "type" => "replay", "id" => 10, "name" => "go to billing", "app" => "Safari",
             "routine" => routine([entry({ "action" => "open", "url" => "https://github.com" }, site: ""),
                                   entry({ "action" => "click", "says" => "Save", "wait" => 0.2 })]) }
    with_session do |input, output, _, _|
      send_line(input, data)
      done = collect(output) { %w[done failed].include?(_1["type"]) }.last
      assert_equal "failed", done["type"], done.inspect
      assert_match(/Stopped/, done["text"])
    end
    assert_empty pi_log
    assert_equal(2, tool_log.count { !_1["check_only"] })
  end

  def test_a_routine_with_an_action_or_field_not_on_the_list_is_refused_at_run_time
    responses([])
    bad = routine([entry({ "action" => "hide", "app" => "Notes" }, app: "Notes", bundle: "com.apple.Notes", site: "")],
                  app: "Notes", bundle: "com.apple.Notes", site: "")
    data = { "type" => "replay", "id" => 11, "name" => "go to billing", "app" => "Safari", "routine" => bad }
    with_session do |input, output, _, _|
      send_line(input, data)
      done = collect(output) { %w[done failed].include?(_1["type"]) }.last
      assert_equal "failed", done["type"]
      assert_match(/hide/, done["text"])
    end
    assert_empty tool_log
    assert_empty pi_log
  end

  def test_pi_cannot_act_or_end_the_replay_it_is_not_part_of
    front("Safari", "com.apple.Safari")
    site("github.com")
    responses(Array.new(4) { { "code" => 0, "out" => "ok\n" } })
    with_session do |input, output, _, _|
      send_line(input, { "type" => "request", "id" => 1, "text" => "hello", "app" => "Safari" })
      first = collect(output) { %w[done failed].include?(_1["type"]) }.last
      assert_equal "done", first["type"]
      File.write(File.join(@dir, "stray"), "")
      data = { "type" => "replay", "id" => 2, "name" => "go to billing", "app" => "Safari",
               "routine" => routine([entry({ "action" => "open", "url" => "https://github.com/settings/billing" },
                                           site: ""),
                                     entry({ "action" => "click", "says" => "Save", "wait" => 0.2 })]) }
      send_line(input, data)
      lines = collect(output) { %w[done failed].include?(_1["type"]) }
      done = lines.last
      assert_equal "done", done["type"], done.inspect
      assert_equal true, done["replayed"]
      assert_equal "Done.", done["text"]
      assert_equal 2, done["ran"].size
      steps = lines.select { _1["type"] == "step" }.map { _1["text"].delete_prefix("Replay: ") }
      assert_equal ["Open https://github.com/settings/billing", "Click “Save”"], steps
    end
    assert_equal 1, pi_starts
    assert_empty(tool_log.select { _1["batch"]&.any? { |step| step["url"] == "https://example.org" } })
    assert(pi_log.any? { _1["type"] == "extension_ui_response" && _1["id"] == "stray1" && _1["cancelled"] == true })
    refute_includes JSON.generate(pi_log), "Stray message"
  end

  def test_without_an_agent_a_replay_never_starts_pi_and_cannot_hand_over
    site("gitlab.com")
    responses([])
    data = { "type" => "replay", "id" => 23, "name" => "go to billing", "app" => "Safari", "agent" => false,
             "routine" => routine([entry({ "action" => "click", "says" => "Save", "wait" => 0.2 })]) }
    with_session do |input, output, _, _|
      send_line(input, data)
      failed = collect(output) { %w[done failed].include?(_1["type"]) }.last
      assert_equal "failed", failed["type"], failed.inspect
      assert_includes failed["text"], "not turned on"
      assert_includes failed["text"], "expected Safari at github.com"
    end
    assert_equal 0, pi_starts
    assert_empty pi_log
  end

  def test_a_replay_without_pi_installed_still_runs
    responses([{ "code" => 0, "out" => "ok\n" }])
    data = { "type" => "replay", "id" => 24, "name" => "go to billing", "app" => "Safari",
             "routine" => routine([entry({ "action" => "open", "url" => "https://github.com/settings/billing" },
                                         site: "")]) }
    env = @env.merge("WRANGLE_PI" => File.join(@dir, "missing pi"))
    Open3.popen3(env, RbConfig.ruby, Wrangle::AgentCommand::EXE, "agent", "--session") do |input, output, err, child|
      send_line(input, data)
      lines = Timeout.timeout(15) do
        list = []
        loop do
          raw = output.gets or flunk("session ended: #{err.read}")
          list << JSON.parse(raw)
          break if %w[done failed].include?(list.last["type"])
        end
        list
      end
      done = lines.last
      assert_equal "done", done["type"], done.inspect
      assert_equal true, done["replayed"]
      assert_equal "Done.", done["text"]
      input.close
      Timeout.timeout(10) { child.value }
    end
    refute_path_exists File.join(@dir, "pi_starts")
  end

  def test_an_unconfirmed_replay_done_carries_no_ran_or_end
    session = Wrangle::AgentSession.new(binary: @fake, front: nil)
    session.instance_variable_set(:@dir, @dir)
    session.define_singleton_method(:end_tool) { nil }
    session.define_singleton_method(:release_pointer) { nil }
    session.define_singleton_method(:hold) { |_| nil }
    session.define_singleton_method(:request_end) do |_|
      { "app" => "Notes", "bundle" => "com.apple.Notes", "site" => "" }
    end
    run = Wrangle::AgentRun.new
    run.record_ran("step" => { "action" => "click", "says" => "Save" }, "app" => "Notes", "bundle" => "com.apple.Notes",
                   "site" => "", "said" => true, "changed" => true)
    session.instance_variable_set(:@run, run)
    session.instance_variable_set(:@request, { id: 5 })
    out, = capture_io { session.send(:replay_done, text: "Done, but could not confirm the end.", confirmed: false) }
    line = JSON.parse(out.lines.last)
    assert_equal "done", line["type"]
    assert_equal true, line["replayed"]
    refute line.key?("ran")
    refute line.key?("end")
    session.instance_variable_set(:@request, { id: 6 })
    out, = capture_io { session.send(:replay_done, text: "Done.", confirmed: true) }
    line = JSON.parse(out.lines.last)
    assert_equal 1, line["ran"].size
    assert_equal "Notes", line.dig("end", "app")
  end

  def test_a_stop_between_steps_leaves_the_session_and_pi_alive_after_settle
    File.write(File.join(@dir, "slow_front"), "")
    responses([{ "code" => 0, "out" => "ok\n" }])
    steps = [entry({ "action" => "open", "url" => "https://github.com/settings/billing" }, site: ""),
             entry({ "action" => "click", "says" => "Save", "wait" => 0.2 })]
    data = { "type" => "replay", "id" => 30, "name" => "go to billing", "app" => "Safari",
             "routine" => routine(steps) }
    with_session do |input, output, _, _|
      send_line(input, data)
      sleep 0.05 until File.exist?(File.join(@dir, "tool_log"))
      sleep 0.25
      send_line(input, { "type" => "stop" })
      failed = collect(output) { %w[failed done].include?(_1["type"]) }.last
      assert_equal "failed", failed["type"]
      assert_equal "Stopped", failed["text"]
      sleep 5.2
      FileUtils.rm_f(File.join(@dir, "slow_front"))
      send_line(input, { "type" => "request", "id" => 31, "text" => "hello", "app" => "Safari" })
      done = collect(output) { %w[done failed].include?(_1["type"]) }.last
      assert_equal "done", done["type"], done.inspect
      assert_equal "Did Spoken request: hello", done["text"]
    end
    assert_equal 1, pi_starts
  end

  def test_a_replay_aborts_a_running_pi_turn_and_ignores_its_late_events
    File.write(File.join(@dir, "running"), "")
    File.write(File.join(@dir, "late_abort"), "")
    responses([{ "code" => 0, "out" => "ok\n", "sleep" => 0.6 }])
    data = { "type" => "replay", "id" => 32, "name" => "go to billing", "app" => "Safari",
             "routine" => routine([entry({ "action" => "open", "url" => "https://github.com/settings/billing" },
                                         site: "")]) }
    with_session do |input, output, _, _|
      send_line(input, { "type" => "request", "id" => 31, "text" => "hello", "app" => "Safari" })
      done = collect(output) { %w[done failed].include?(_1["type"]) }.last
      assert_equal "done", done["type"]
      sleep 0.2
      send_line(input, data)
      lines = collect(output) { %w[done failed].include?(_1["type"]) }
      done = lines.last
      assert_equal "done", done["type"], done.inspect
      assert_equal "Done.", done["text"]
      refute(lines.any? { _1["type"] == "step" && _1["text"].to_s.include?("late") })
    end
    types = pi_log.map { _1["type"] }
    assert_includes types, "abort"
    refute_includes JSON.generate(pi_log), "Late message"
  end

  def test_a_handover_prompt_waits_for_the_aborted_turn_and_its_settle_does_not_end_the_request
    File.write(File.join(@dir, "running"), "")
    File.write(File.join(@dir, "late_abort"), "")
    responses([{ "code" => 5, "out" => "", "err" => "a menu or prompt is open; nothing was chosen\n" }])
    data = { "type" => "replay", "id" => 33, "name" => "go to billing", "app" => "Safari",
             "routine" => routine([entry({ "action" => "open", "url" => "https://github.com/settings/billing" },
                                         site: "")]) }
    with_session do |input, output, _, _|
      send_line(input, { "type" => "request", "id" => 31, "text" => "hello", "app" => "Safari" })
      assert_equal "done", collect(output) { %w[done failed].include?(_1["type"]) }.last["type"]
      sleep 0.2
      send_line(input, data)
      done = collect(output) { %w[done failed].include?(_1["type"]) }.last
      assert_equal "done", done["type"], done.inspect
      assert_equal "Done by agent after abort", done["text"]
      assert_equal true, done["repaired"]
    end
    types = pi_log.map { _1["type"] }
    assert_operator types.index("abort"), :<, types.rindex("prompt")
    refute_includes JSON.generate(pi_log), "Late message"
  end

  def test_a_handover_prompt_goes_after_two_seconds_if_the_aborted_turn_never_settles
    File.write(File.join(@dir, "running"), "")
    File.write(File.join(@dir, "no_settle_abort"), "")
    responses([{ "code" => 5, "out" => "", "err" => "a menu or prompt is open; nothing was chosen\n" }])
    data = { "type" => "replay", "id" => 34, "name" => "go to billing", "app" => "Safari",
             "routine" => routine([entry({ "action" => "open", "url" => "https://github.com/settings/billing" },
                                         site: "")]) }
    with_session do |input, output, _, _|
      send_line(input, { "type" => "request", "id" => 31, "text" => "hello", "app" => "Safari" })
      assert_equal "done", collect(output) { %w[done failed].include?(_1["type"]) }.last["type"]
      sleep 0.2
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      send_line(input, data)
      done = collect(output) { %w[done failed].include?(_1["type"]) }.last
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      assert_equal "done", done["type"], done.inspect
      assert_equal "Done by agent", done["text"]
      assert_operator elapsed, :>=, 1.8
    end
    assert_includes pi_log.map { _1["type"] }, "abort"
  end

  def test_a_handover_with_no_pi_turn_sends_no_abort_and_waits_for_nothing
    responses([{ "code" => 5, "out" => "", "err" => "a menu or prompt is open; nothing was chosen\n" }])
    data = { "type" => "replay", "id" => 35, "name" => "go to billing", "app" => "Safari",
             "routine" => routine([entry({ "action" => "open", "url" => "https://github.com/settings/billing" },
                                         site: "")]) }
    with_session do |input, output, _, _|
      send_line(input, { "type" => "request", "id" => 30, "text" => "hello", "app" => "Safari" })
      assert_equal "done", collect(output) { %w[done failed].include?(_1["type"]) }.last["type"]
      # An ordinary request, to know how slow this computer is just now.
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      send_line(input, { "type" => "request", "id" => 31, "text" => "hello", "app" => "Safari" })
      assert_equal "done", collect(output) { %w[done failed].include?(_1["type"]) }.last["type"]
      usual = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      send_line(input, data)
      done = collect(output) { %w[done failed].include?(_1["type"]) }.last
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      assert_equal "done", done["type"], done.inspect
      assert_equal "Done by agent", done["text"]
      assert_operator elapsed, :<, 1.5 + (usual * 3)
    end
    refute_includes pi_log.map { _1["type"] }, "abort"
  end

  def test_an_existing_agent_run_still_works_and_done_carries_ran_and_end
    front("Notes", "com.apple.Notes")
    site("")
    responses([{ "code" => 0, "out" => "ok\n" }])
    with_session do |input, output, _, _|
      send_line(input, { "type" => "request", "id" => 12, "text" => "AGENT_STEP_TEST", "app" => "Notes" })
      done = collect(output) { %w[done failed].include?(_1["type"]) }.last
      assert_equal "done", done["type"]
      assert_equal "Did it", done["text"]
      assert_equal(["open"], done["ran"].map { _1.dig("step", "action") })
      assert_equal({ "app" => "Notes", "bundle" => "com.apple.Notes", "site" => "" }, done["end"])
    end
  end
end
