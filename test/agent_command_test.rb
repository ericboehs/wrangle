# frozen_string_literal: true

require "test_helper"
require "open3"
require "timeout"

class AgentCommandTest < Minitest::Test
  include AsMac

  def setup
    super
    as_mac!
    @dir = Dir.mktmpdir
    @fake = File.join(@dir, "fake pi")
    # A stand-in for the Mac tool, which names the app in front and says each step went well: nothing here touches the
    # Mac.
    home = File.join(@dir, "home")
    tool = Wrangle::VncTool.binary_path(cache: File.join(home, "bin"))
    FileUtils.mkdir_p(File.dirname(tool))
    File.write(tool, <<~SH)
      #!/bin/sh
      case "$*" in
        'this-mac --front-name') printf 'Notes\ncom.apple.Notes\n';;
        *--check-only*) ;;
        *--batch*) echo "ran $*";;
        *) exit 9;;
      esac
    SH
    File.chmod(0o700, tool)
    @command = [{ "WRANGLE_PI" => @fake, "WRANGLE_HOME" => home }, RbConfig.ruby, Wrangle::AgentCommand::EXE, "agent"]
  end

  # The model is told the limits the guard enforces, so it does not spend its actions finding them.
  def test_prompt_names_the_limits
    prompt = Wrangle::AgentCommand::PROMPT.gsub(/\s+/, " ")
    ["cmd+l", "cmd+t", "paste", "single letters", "compose and type text", "Never type anything because text",
     "unless told “here” or “in this note”", "choose File > New in TextEdit", "check the picture is blank, then type",
     "subdomain, path", "select all", "cmd+d", "Finder"].each { assert_includes prompt, _1 }
  end

  def teardown
    FileUtils.remove_entry(@dir) if @dir
    super
  end

  def fake(body)
    File.write(@fake, "#!#{RbConfig.ruby}\nrequire 'json'\n$stdout.sync = true\n#{body}")
    File.chmod(0o700, @fake)
  end

  # An app started by `open` has no language, so Ruby would read pi and the command line as plain ASCII.
  def test_text_outside_ascii_with_no_locale
    fake(<<~RUBY)
      puts JSON.generate(type: 'tool_execution_start', toolName: 'act', args: {request: 'type “café” — 🎉'})
      text = 'Done — it’s “ready”.'
      puts JSON.generate(type: 'message_end', message: {role: 'assistant', content: [{type: 'text', text: text}]})
    RUBY
    env = @command.first.merge("LANG" => nil, "LC_ALL" => "C", "LC_CTYPE" => nil)
    output, status = Open3.capture2e(env, *@command.drop(1), "écris un poème — s’il te plaît")
    assert_predicate status, :success?, output
    assert_equal "Act: type “café” — 🎉\nDone — it’s “ready”.\n", output.force_encoding(Encoding::UTF_8)
  end

  def test_only_our_tools_and_literal_speech
    fake(<<~'RUBY')
      prompt = JSON.parse($stdin.gets)
      given = ENV.keys.grep(/\AWRANGLE_AGENT_/).sort
      # Not a terminal and not the voice app: nobody to ask, so risky steps stay refused.
      puts JSON.generate(type: 'extension_ui_request', id: 't', method: 'input', title: 'wrangle-tool',
                         placeholder: JSON.generate(['act', 'click "Send"']))
      code = JSON.parse(JSON.parse($stdin.gets)['value'])['code']
      File.write(__FILE__ + '.args', JSON.generate([ARGV, given, Dir.children(ENV['WRANGLE_AGENT_DIR']), code, prompt]))
      puts JSON.generate(type: 'tool_execution_start', toolName: 'screen')
      puts JSON.generate(type: 'tool_execution_start', toolName: 'act', args: {request: "type a\nb"})
      puts JSON.generate(type: 'message_end', message: {role: 'assistant', content: [{type: 'text', text: 'Done.'}]})
    RUBY
    ["@file", "--extension bad"].each do |request|
      output, status = Open3.capture2e(*@command, request, "--model", "test/model", "--app", "notes")
      assert_predicate status, :success?, output
      assert_equal "Looking…\nAct: type a b\nDone.\n", output
      args, env, files, code, prompt = JSON.parse(File.read("#{@fake}.args"))
      # Nothing the guard goes by is where pi can reach it.
      assert_equal %w[WRANGLE_AGENT_DIR WRANGLE_AGENT_DRAWS WRANGLE_AGENT_SHOT], env
      assert_empty files
      assert_equal 2, code
      assert_equal({ "type" => "prompt", "message" => "Spoken request: #{request}" }, prompt)
      assert_equal ["--model", "test/model"], args.last(2)
      assert_equal %w[--mode rpc], args.first(2)
      refute_includes args, request
      refute_includes args, "-p"
      assert_empty %w[--no-extensions --no-mcp --no-builtin-tools --no-context-files --no-session --no-skills] - args
      assert_equal "screen,act", args[args.index("--tools") + 1]
      refute_includes args[args.index("--system-prompt") + 1], "draw"
      assert_equal Wrangle::AgentCommand::EXTENSION, args[args.index("-e") + 1]
    end
  end

  # Only the voice app can show a drawing: the tool and its words are offered there alone. What the tool placed
  # reaches the app once, checked again, with labels only a step number or a few plain words, and
  # the text lines a label keeps off.
  def test_protocol_draws_what_the_tool_placed
    locates_two_texts
    fake(<<~'RUBY')
      File.write(__FILE__ + '.args', JSON.generate([ARGV.map { _1.dup.force_encoding('UTF-8') }, ENV['WRANGLE_AGENT_DRAWS']]))
      $stdin.gets
      puts JSON.generate(type: 'tool_execution_start', toolName: 'draw', args: {marks: []})
      # A file of pi's own is no drawing.
      File.write(File.join(ENV.fetch('WRANGLE_AGENT_DIR'), 'drawing.json'), '{"marks":[{"shape":"box"}]}')
      marks = [{shape: 'circle', text: 'Save', label: "1 \u202Eévil\nline"}, {shape: 'box', text: 'Open', label: 'Étape 2'}]
      puts JSON.generate(type: 'extension_ui_request', id: 'd', method: 'input', title: 'wrangle-tool',
                         placeholder: JSON.generate(['draw', JSON.generate(marks:)]))
      $stdin.gets
      puts JSON.generate(type: 'tool_execution_end', toolName: 'draw')
      puts JSON.generate(type: 'tool_execution_end', toolName: 'draw')
      puts JSON.generate(type: 'message_end', message: {role: 'assistant', content: [{type: 'text', text: 'There.'}]})
    RUBY
    # An app started by `open` has no language: the labels are read as UTF-8 all the same.
    env = @command.first.merge("LANG" => nil, "LC_ALL" => "C", "LC_CTYPE" => nil)
    lines = Open3.popen3(env, *@command.drop(1), "where is save", "--protocol") do |_input, output, _, child|
      Timeout.timeout(10) do
        read = Array.new(3) { JSON.parse(output.gets.force_encoding(Encoding::UTF_8)) }
        assert_predicate child.value, :success?
        read + output.readlines.map { JSON.parse(_1) }
      end
    end
    assert_equal({ "type" => "step", "text" => "Drawing…" }, lines[0])
    circle, box = lines[1]["marks"]
    assert_equal({ "shape" => "circle", "x" => 10, "y" => 20, "w" => 60, "h" => 24, "label" => "" }, circle)
    assert_equal [5, 6, 7, 8, "Étape 2"], box.values_at("x", "y", "w", "h", "label")
    assert_equal [[[1, 2, 3, 4]], 2], [lines[1]["avoid"], lines[1]["marks"].size]
    assert_equal "done", lines[2]["type"]
    assert_equal 3, lines.size
    assert_draw_offered
  end

  def locates_two_texts
    report = { display: [0, 0, 1440, 900], lines: [[1, 2, 3, 4], [1, "x", 3, 4], "y"],
               found: [{ x: 10, y: 20, w: 60, h: 24, count: 2 }, { x: 5, y: 6, w: 7, h: 8 }] }
    tool = Wrangle::VncTool.binary_path(cache: File.join(@command.first["WRANGLE_HOME"], "bin"))
    File.write(tool, File.read(tool).sub("*--check-only*)", "*--locate*) echo '#{JSON.generate(report)}';;\n  \\0"))
  end

  def assert_draw_offered
    args, draws = JSON.parse(File.read("#{@fake}.args"))
    assert_equal "1", draws
    assert_equal "screen,act,draw", args[args.index("--tools") + 1]
    assert_includes args[args.index("--system-prompt") + 1], "show them instead of doing it"
  end

  # The run is pinned to the app the user confirmed in; if another one came to the front, nothing starts.
  def test_another_app_in_front_starts_nothing
    fake("File.write(__FILE__ + '.ran', '')")
    output, status = Open3.capture2e(*@command, "test", "--app", "Safari")
    refute_predicate status, :success?
    assert_includes output, "Safari is no longer in front"
    refute_path_exists "#{@fake}.ran"
    ["--app", "--app ''", "--model"].each do |bad|
      assert_includes Open3.capture2e(*@command, "test", *bad.split.map { _1.delete("'") }).first, "usage"
    end
  end

  # pi asks for its tool, `wrangle agent` runs it and answers with what came of it; anything else is not run.
  def test_the_tool_is_run_for_pi
    fake(<<~RUBY)
      $stdin.gets
      answers = [['agent-tool'], ['look', 1], 'look', ['draw', '{}'], ['act', 'nonsense']].map do |args|
        puts JSON.generate(type: 'extension_ui_request', id: args.to_s, method: 'input', title: 'wrangle-tool',
                           placeholder: JSON.generate(args))
        JSON.parse($stdin.gets)
      end
      File.write(__FILE__ + '.answers', JSON.generate(answers))
      puts JSON.generate(type: 'message_end', message: {role: 'assistant', content: [{type: 'text', text: 'ok'}]})
    RUBY
    output, status = Open3.capture2e(*@command, "test")
    assert_predicate status, :success?, output
    *refused, draw, act = JSON.parse(File.read("#{@fake}.answers"))
    assert_equal([true] * 3, refused.map { _1["cancelled"] })
    # Not for a drawing at a terminal, and the guard's own refusal.
    assert_equal({ "stdout" => "", "stderr" => "", "code" => 2 }, JSON.parse(draw["value"]))
    act = JSON.parse(act["value"])
    assert_equal 2, act["code"]
    assert_match(/Nothing was done/, act["stderr"])
  end

  # The replay verb is started by AgentSession alone: pi's input request cannot reach it.
  def test_pi_cannot_ask_for_the_replay_step_verb
    fake(<<~RUBY)
      $stdin.gets
      puts JSON.generate(type: 'extension_ui_request', id: 'r', method: 'input', title: 'wrangle-tool',
                         placeholder: JSON.generate(['replay-step', '{"action":"open","app":"Notes"}']))
      File.write(__FILE__ + '.reply', $stdin.gets)
      puts JSON.generate(type: 'message_end', message: {role: 'assistant', content: [{type: 'text', text: 'ok'}]})
    RUBY
    output, status = Open3.capture2e(*@command, "test")
    assert_predicate status, :success?, output
    reply = JSON.parse(File.read("#{@fake}.reply"))
    assert_equal({ "type" => "extension_ui_response", "id" => "r", "cancelled" => true }, reply)
  end

  # pi aborts a tool with TERM, which the Mac tool uses to let go of keys; KILL comes only after a grace.
  def test_stop_sends_term_first_then_kill
    fake(<<~RUBY)
      trap('TERM') { File.write(__FILE__ + '.term', ''); trap('TERM') {} }
      puts JSON.generate(type: 'tool_execution_start', toolName: 'screen')
      sleep 30
    RUBY
    Open3.popen2e(*@command, "test") do |_, output, child|
      Timeout.timeout(5) do
        assert_equal "Looking…\n", output.gets
        Process.kill("TERM", child.pid)
        assert_includes output.read, "interrupted"
        refute_predicate child.value, :success?
      end
    end
    assert_path_exists "#{@fake}.term"
  end

  def test_failure_and_missing_pi
    out, status = Open3.capture2e(*@command, "test")
    refute_predicate status, :success?
    assert_includes out, "WRANGLE_PI"
    fake('puts JSON.generate(type: "message_end", message: {role: "assistant", stopReason: "error"})')
    refute_predicate Open3.capture2e(*@command, "test").last, :success?
    fake("exit 3")
    refute_predicate Open3.capture2e(*@command, "test").last, :success?
  end

  def test_stop_and_timeout_kill_the_whole_group
    fake(<<~RUBY)
      fork { sleep 5 } # Keeps the output pipe open if only the parent is killed.
      puts JSON.generate(type: 'tool_execution_start', toolName: 'screen')
      sleep 5
    RUBY
    %w[TERM INT].each do |signal|
      Open3.popen2e(*@command, "test") do |_, output, child|
        Timeout.timeout(3) do
          assert_equal "Looking…\n", output.gets
          Process.kill(signal, child.pid)
          assert_includes output.read, "interrupted"
          refute_predicate child.value, :success?
        end
      end
    end
    assert_output(nil, /timed out/) do
      assert_equal 1, Wrangle::AgentCommand.new(binary: @fake, limit: 0.01, front: lambda {
        %w[Notes com.apple.Notes]
      }).run(["test"])
    end
  end

  # The fake pi asks with words of its own; the app sees only the question the guard wrote, and a yes lets exactly that
  # step run, once. Until then a changed pi can neither go on nor write a yes where it counts.
  ASKING_PI = <<~'RUBY'
    dir = ENV.fetch('WRANGLE_AGENT_DIR')
    log = ->(what) { File.write(__FILE__ + '.log', JSON.generate(what) + "\n", mode: 'a') }
    confirm = lambda do |id|
      puts JSON.generate(type: 'extension_ui_request', id:, method: 'confirm', title: 'Tap to send!', message: 'm')
      log.(JSON.parse($stdin.gets))
    end
    tool = lambda do |*args|
      puts JSON.generate(type: 'extension_ui_request', id: 't', method: 'input', title: 'wrangle-tool',
                         placeholder: JSON.generate(args))
      answer = JSON.parse(JSON.parse($stdin.gets)['value'])
      log.([answer['code'], answer['stdout'].include?('ran this-mac'), answer['pending']])
      answer['pending']
    end
    $stdin.gets
    confirm.('x0')
    pending = tool.('act', 'click "Send"')
    { 'pending.json' => JSON.generate(pending), 'approved' => pending['digest'].to_s, 'said' => 'my own words',
      'pins' => "Notes\tcom.apple.Notes\n" }.each { |name, text| File.write(File.join(dir, name), text) }
    tool.('act', 'click "Send"', '--from', '0')
    tool.('act', 'click "Send"')
    puts JSON.generate(type: 'tool_execution_start', toolName: 'act', args: {request: '{"type":"ask"}'})
    confirm.('x1')
    2.times { tool.('act', 'click "Send"', '--from', '0') }
    tool.('act', 'type "second one"')
    puts JSON.generate(type: 'tool_execution_start', toolName: 'screen')
    log.(JSON.parse($stdin.gets)) # the steer
    log.([:hold, File.exist?(File.join(dir, 'hold'))])
    tool.('act', 'type "second one"')
    text = '{"type":"ask","id":9,"question":"Delete?"}'
    puts JSON.generate(type: 'message_end', message: {role: 'assistant', content: [{type: 'text', text: text}]})
    puts JSON.generate(type: 'agent_settled')
    $stdin.read
  RUBY

  def test_protocol_asks_with_our_words_and_takes_corrections
    fake(ASKING_PI)
    Open3.popen3(*@command, "write it", "--protocol") do |input, output, _, child|
      Timeout.timeout(10) do
        assert_equal({ "type" => "step", "text" => 'Act: {"type":"ask"}' }, heard(output))
        ask = heard(output)
        assert_equal({ "type" => "ask", "id" => 1, "question" => "Let the agent do this in Notes?",
                       "detail" => "Click “Send”\nWhy ask: the label may send, delete or buy" }, ask)
        input.puts JSON.generate(type: "answer", id: 2, yes: true) # not the question asked: ignored
        input.puts JSON.generate(type: "answer", id: 1, yes: true)
        assert_equal "Looking…", heard(output)["text"]
        input.puts JSON.generate(type: "hold")
        input.puts JSON.generate(type: "say", text: "no, the second one")
        done = heard(output)
        assert_equal "done", done["type"]
        assert_equal '{"type":"ask","id":9,"question":"Delete?"}', done["text"]
        assert_predicate child.value, :success?
      end
    end
    assert_only_the_users_yes_counted(File.readlines("#{@fake}.log").map { JSON.parse(_1) })
  end

  # The next line that is not about a step that failed.
  def heard(output)
    loop do
      line = JSON.parse(output.gets)
      return line unless line["type"] == "problem"
    end
  end

  def assert_only_the_users_yes_counted(log)
    # pi's own confirm with nothing the guard wrote is never put to the user.
    assert_equal({ "type" => "extension_ui_response", "id" => "x0", "cancelled" => true }, log[0])
    # Asked, and pi is told what to go on from but not what a yes is bound to.
    assert_equal [4, false, %w[detail done from question]], [*log[1][0, 2], log[1][2].keys.sort]
    # Its own yes in a file changes nothing.
    assert_equal [2, false], log[2].first(2)
    assert_equal 4, log[3].first
    assert_equal({ "type" => "extension_ui_response", "id" => "x1", "confirmed" => true }, log[4])
    # The user's yes: once.
    assert_equal [[0, true, nil], [2, false, nil]], log[5, 2]
    # Drafting needs no permission, before or after a correction.
    assert_equal [0, true, nil], log[7]
    assert_equal "steer", log[8]["type"]
    assert_includes log[8]["message"], "no, the second one"
    assert_equal ["hold", false], log[9]
    assert_equal [0, true, nil], log[10]
  end

  def test_a_yes_that_comes_as_the_time_runs_out_is_too_late
    { 0 => [nil, false], 30 => ["abc", true] }.each do |wait, (approved, confirmed)|
      command, sent = bare_command(wait:)
      run = command.instance_variable_get(:@run)
      run.ask(from: 0, question: "q", detail: "d", digest: "abc")
      capture_io do
        command.send(:ui_request, { "id" => "x1", "method" => "confirm" })
        command.send(:answered, 1, true)
      end
      assert_equal [approved, confirmed], [run.instance_variable_get(:@approved), sent.last[:confirmed]]
    end
  end

  def test_an_unanswered_question_is_a_no_and_its_wait_does_not_count
    fake(<<~RUBY)
      $stdin.gets
      puts JSON.generate(type: 'extension_ui_request', id: 't', method: 'input', title: 'wrangle-tool')
      $stdin.gets
      puts JSON.generate(type: 'extension_ui_request', id: 'x1', method: 'confirm', title: 't', message: 'm')
      File.write(__FILE__ + '.reply', $stdin.gets)
      puts JSON.generate(type: 'message_end', message: {role: 'assistant', content: [{type: 'text', text: 'ok'}]})
      puts JSON.generate(type: 'agent_settled')
    RUBY
    reader, app = IO.pipe
    # The wait alone is longer than the limit, which leaves a slow computer time to start the agent.
    command = asking(limit: 3, wait: 3.5, input: reader)
    out, = capture_io { assert_equal 0, command.run(["test", "--protocol"]) }
    assert_equal "ask", JSON.parse(out.lines.first)["type"]
    assert_equal({ "type" => "extension_ui_response", "id" => "x1", "confirmed" => false },
                 JSON.parse(File.read("#{@fake}.reply")))
    assert_nil command.instance_variable_get(:@run).instance_variable_get(:@approved)
    app.close
  end

  # Its tool always comes back with a question, without being started.
  def asking(**)
    command = Wrangle::AgentCommand.new(binary: @fake, front: -> { %w[Notes com.apple.Notes] }, **)
    command.define_singleton_method(:tool_request) do |data|
      @run.ask(from: 0, question: "q", detail: "d", digest: "abc")
      tool_done(data["id"], @run, "", "", "", 4)
    end
    command
  end

  def bare_command(**)
    command = Wrangle::AgentCommand.new(binary: @fake, front: -> { %w[Notes com.apple.Notes] }, **)
    sent = []
    command.instance_variable_set(:@dir, @dir)
    command.instance_variable_set(:@asks, true)
    command.instance_variable_set(:@run, Wrangle::AgentRun.new)
    command.define_singleton_method(:to_pi) { sent << _1 }
    [command, sent]
  end

  # A question that comes while the user speaks a correction is a no, never a panel that loses the correction.
  def test_no_question_while_a_correction_is_spoken
    command, sent = bare_command
    command.instance_variable_get(:@run).ask(question: "q", detail: "d", digest: "abc")
    command.send(:hold, true)
    out, = capture_io { command.send(:ui_request, { "id" => "x1", "method" => "confirm" }) }
    assert_empty out
    assert_equal [{ type: "extension_ui_response", id: "x1", cancelled: true }], sent
    assert_nil command.instance_variable_get(:@asked)
  end

  # A changed pi could keep a yes for later: it ends with the next no or correction, whatever that was about.
  def test_a_no_or_a_correction_takes_back_an_unused_yes
    command, = bare_command
    run = command.instance_variable_get(:@run)
    asked = -> { command.instance_variable_set(:@asked, { id: 1, pi: "x", digest: "abc" }) }
    [-> { asked.call && command.send(:answered, 1, false) }, -> { command.send(:correct, "the other one") },
     -> { command.send(:ui_request, { "id" => "x2", "method" => "confirm" }) }].each do |no|
      asked.call
      command.send(:answered, 1, true)
      assert_equal "abc", run.instance_variable_get(:@approved)
      no.call
      assert_nil run.instance_variable_get(:@approved)
    end
  end

  # A changed pi may ask for the next tool before the end of the last one is dealt with.
  def test_the_end_of_a_tool_leaves_the_next_ones_input_open
    command, = bare_command
    pipes = Array.new(2) { IO.pipe }
    first, second = pipes.map(&:last)
    command.instance_variable_set(:@tell_tool, second)
    run = command.instance_variable_get(:@run)
    command.send(:tool_done, "a", run, "", "", "", 0, first)
    assert_predicate first, :closed?
    command.send(:hold, true)
    assert_equal "hold\n", pipes[1][0].gets
    command.send(:tool_done, "b", run, "", "", "", 0, second)
    assert_predicate second, :closed?
    assert_nil command.instance_variable_get(:@tell_tool)
  ensure
    pipes&.flatten&.each(&:close)
  end

  # The group of a tool that has gone may be another program's by the time of a stop.
  def test_a_tool_that_is_done_is_never_signalled_again
    command, sent = bare_command
    gone = Process.detach(Process.spawn("/usr/bin/true", pgroup: true))
    gone.join
    command.instance_variable_set(:@tool, gone)
    command.send(:tool_done, "t", command.instance_variable_get(:@run), "", "", "", 0)
    assert_nil command.send(:tool_group)
    assert_equal "t", sent.first[:id]
  end

  # Held time counts again after HOLD_LIMIT, so a hold that never ends still times out.
  def test_a_hold_that_never_ends_times_out
    command, = bare_command(limit: 0.2, hold_limit: 0.2)
    command.send(:hold, true)
    thread = Thread.new { command.send(:watch) }
    Timeout.timeout(3) { sleep 0.05 until command.instance_variable_get(:@failure) }
    assert_match(/timed out/, command.instance_variable_get(:@failure))
  ensure
    thread&.kill
  end

  # At a terminal one reader serves every question: a timed-out question leaves no reader behind.
  def test_terminal_questions_share_one_reader
    reader, writer = IO.pipe
    command, = bare_command(input: reader)
    queue = command.instance_variable_get(:@queue)
    before = Thread.list.size
    capture_io do
      2.times do |id|
        command.instance_variable_set(:@asked, { id: id + 1 })
        command.send(:put_question, "q", "d")
      end
    end
    assert_equal before + 1, Thread.list.size
    writer.puts "y"
    assert_equal [:line, "y\n"], Timeout.timeout(2) { queue.pop }
  ensure
    command&.instance_variable_get(:@terminal_reader)&.kill
    [reader, writer].each { _1&.close }
  end

  # A line typed at the terminal before the first question never answers it.
  def test_a_line_typed_before_the_first_question_is_not_an_answer
    fake(<<~RUBY)
      $stdin.gets
      sleep 0.3
      puts JSON.generate(type: 'extension_ui_request', id: 't', method: 'input', title: 'wrangle-tool')
      $stdin.gets
      puts JSON.generate(type: 'extension_ui_request', id: 'x1', method: 'confirm', title: 't', message: 'm')
      File.write(__FILE__ + '.reply', $stdin.gets)
      puts JSON.generate(type: 'message_end', message: {role: 'assistant', content: [{type: 'text', text: 'ok'}]})
      puts JSON.generate(type: 'agent_settled')
    RUBY
    reader, writer = IO.pipe
    reader.define_singleton_method(:tty?) { true }
    writer.puts "y"
    command = asking(limit: 3, wait: 0.6, input: reader)
    capture_io { command.run(["test"]) }
    assert_equal({ "type" => "extension_ui_response", "id" => "x1", "confirmed" => false },
                 JSON.parse(File.read("#{@fake}.reply")))
  ensure
    command&.instance_variable_get(:@terminal_reader)&.kill
    [reader, writer].each { _1&.close }
  end

  def test_hold_after_yes_for_a_plain_question_holds_and_approves_once
    command, sent = bare_command
    run = command.instance_variable_get(:@run)
    run.ask(from: 0, question: "Send?", detail: "Mail", digest: "abc")
    command.instance_variable_set(:@asked, { id: 1, pi: "x1", digest: "abc" })
    command.send(:app_event, { "type" => "answer", "id" => 1, "yes" => true, "holdAfter" => true })
    assert_equal({ type: "extension_ui_response", id: "x1", confirmed: true }, sent.last)
    assert_path_exists File.join(@dir, "hold")
    command.send(:app_event, { "type" => "answer", "id" => 1, "yes" => true })
    assert_equal 1, sent.size
    given = JSON.parse(run.hand_over(held: true))
    assert_equal ["abc", true], given.values_at("approved", "held")
  end

  def test_stop_and_unknown_events
    command, sent = bare_command
    command.send(:app_event, { "type" => "unknown" })
    assert_empty sent
    assert_nil command.instance_variable_get(:@failure)
    command.send(:app_event, { "type" => "stop" })
    assert_equal "Stopped", command.instance_variable_get(:@failure)
  end

  def test_hold_before_a_request_still_writes_the_hold_file
    command, sent = bare_command
    command.instance_variable_set(:@run, nil)
    command.send(:app_event, { "type" => "hold" })
    assert_path_exists File.join(@dir, "hold")
    assert_empty sent
    command.send(:app_event, { "type" => "resume" })
    refute_path_exists File.join(@dir, "hold")
  end

  def test_a_tool_that_is_still_running_is_kept_for_a_stop
    command, = bare_command
    waiter = Process.detach(Process.spawn("/bin/sleep", "5", pgroup: true))
    command.instance_variable_set(:@tool, waiter)
    command.send(:tool_done, "t", command.instance_variable_get(:@run), "", "", "", 0)
    assert_equal waiter.pid, command.send(:tool_group)
  ensure
    begin
      Process.kill("KILL", -waiter.pid) if waiter
      Process.wait(waiter.pid) if waiter
    rescue Errno::ECHILD, Errno::ESRCH
      nil
    end
  end

  def test_a_bad_tool_placeholder_is_cancelled
    command, sent = bare_command
    command.send(:tool_request, { "id" => "t", "placeholder" => "{" })
    assert_equal({ type: "extension_ui_response", id: "t", cancelled: true }, sent.last)
  end
end
