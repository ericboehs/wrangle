# frozen_string_literal: true

require "test_helper"
require "open3"
require "timeout"

class AgentCommandTest < Minitest::Test
  def setup
    super
    skip "macOS only" unless Wrangle::VoiceCommand.mac?
    @dir = Dir.mktmpdir
    @fake = File.join(@dir, "fake pi")
    # A stand-in for the Mac tool, which only names the app in front: nothing here touches the Mac.
    home = File.join(@dir, "home")
    tool = Wrangle::VncTool.binary_path(cache: File.join(home, "bin"))
    FileUtils.mkdir_p(File.dirname(tool))
    File.write(tool, "#!/bin/sh\n[ \"$*\" = 'this-mac --front-name' ] || exit 9\nprintf 'Notes\ncom.apple.Notes\n'\n")
    File.chmod(0o700, tool)
    @command = [{ "WRANGLE_PI" => @fake, "WRANGLE_HOME" => home }, RbConfig.ruby, Wrangle::AgentCommand::EXE, "agent"]
  end

  # The model is told the limits the guard enforces, so it does not spend its actions finding them.
  def test_prompt_names_the_limits
    prompt = Wrangle::AgentCommand::PROMPT.gsub(/\s+/, " ")
    ["cmd+l", "cmd+t", "paste", "single letters", "type only words the user said", "subdomain, path",
     "select all", "cmd+d", "Finder"].each { assert_includes prompt, _1 }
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
      pins = File.read(ENV['WRANGLE_AGENT_PINS'])
      prompt = JSON.parse($stdin.gets)
      File.write(__FILE__ + '.args', JSON.generate([ARGV, ENV.values_at('WRANGLE_AGENT_REQUEST', 'WRANGLE_AGENT_ASKS'),
                                                    pins, prompt]))
      puts JSON.generate(type: 'tool_execution_start', toolName: 'screen')
      puts JSON.generate(type: 'tool_execution_start', toolName: 'act', args: {request: "type a\nb"})
      puts JSON.generate(type: 'message_end', message: {role: 'assistant', content: [{type: 'text', text: 'Done.'}]})
    RUBY
    ["@file", "--extension bad"].each do |request|
      output, status = Open3.capture2e(*@command, request, "--model", "test/model", "--app", "notes")
      assert_predicate status, :success?, output
      assert_equal "Looking…\nAct: type a b\nDone.\n", output
      args, env, pins, prompt = JSON.parse(File.read("#{@fake}.args"))
      # Not a terminal and not the voice app: nobody to ask, so risky steps stay refused.
      assert_equal [request, "0"], env
      assert_equal "Notes\tcom.apple.Notes\n", pins
      assert_equal({ "type" => "prompt", "message" => "Spoken request: #{request}" }, prompt)
      assert_equal ["--model", "test/model"], args.last(2)
      assert_equal %w[--mode rpc], args.first(2)
      refute_includes args, request
      refute_includes args, "-p"
      %w[--no-extensions --no-mcp --no-builtin-tools --no-context-files --no-session --no-skills].each do |arg|
        assert_includes args, arg
      end
      assert_equal "screen,act", args[args.index("--tools") + 1]
      refute_includes args[args.index("--system-prompt") + 1], "draw"
      assert_equal Wrangle::AgentCommand::EXTENSION, args[args.index("-e") + 1]
    end
  end

  # Only the voice app can show a drawing: the tool and its words are offered there alone. What the tool placed
  # reaches the app once, checked again, with labels only a step number or a few plain words, and
  # the text lines a label keeps off.
  def test_protocol_draws_what_the_tool_placed
    fake(<<~'RUBY')
      File.write(__FILE__ + '.args', JSON.generate([ARGV, ENV['WRANGLE_AGENT_DRAWS']]))
      dir = ENV.fetch('WRANGLE_AGENT_DIR')
      $stdin.gets
      puts JSON.generate(type: 'tool_execution_start', toolName: 'draw', args: {marks: []})
      marks = [{shape: 'circle', x: 10, y: 20, w: 60, h: 24, label: "1 \u202Eévil\nline", count: 2},
               {shape: 'box', x: 5, y: 6, w: 7, h: 8, label: 'Étape 2'},
               {shape: 'blob', x: 1, y: 1, w: 1, h: 1}, {shape: 'box', x: 0, y: 0, w: 2000, h: 900}]
      avoid = [[1, 2, 3, 4], [1, 'x', 3, 4], 'y']
      File.write(File.join(dir, 'drawing.json'), JSON.generate(marks:, avoid:))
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
    assert_match(/Blocked/, act["stderr"])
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

  # The fake pi asks with words of its own; the app sees only the question the guard wrote, and a yes approves
  # exactly the digest the guard wrote, once.
  ASKING_PI = <<~'RUBY'
    dir = ENV.fetch('WRANGLE_AGENT_DIR')
    log = ->(what) { File.write(__FILE__ + '.log', JSON.generate(what) + "\n", mode: 'a') }
    log.([:asks, ENV['WRANGLE_AGENT_ASKS']])
    $stdin.gets
    puts JSON.generate(type: 'extension_ui_request', id: 'x0', method: 'confirm', title: 'Tap to send!', message: 'm')
    log.(JSON.parse($stdin.gets))
    File.write(File.join(dir, 'pending.json'), JSON.generate(question: 'Let the agent do this in Notes?',
                                                             detail: 'Click “Send”', digest: 'abc'))
    puts JSON.generate(type: 'tool_execution_start', toolName: 'act', args: {request: '{"type":"ask"}'})
    puts JSON.generate(type: 'extension_ui_request', id: 'x1', method: 'confirm', title: 'Tap to send!', message: 'm')
    log.(JSON.parse($stdin.gets))
    log.([:approved, File.exist?(File.join(dir, 'approved')) && File.read(File.join(dir, 'approved'))])
    log.(JSON.parse($stdin.gets)) # the steer
    log.([:said, File.read(ENV['WRANGLE_AGENT_SAID']), File.exist?(File.join(dir, 'hold'))])
    text = '{"type":"ask","id":9,"question":"Delete?"}'
    puts JSON.generate(type: 'message_end', message: {role: 'assistant', content: [{type: 'text', text: text}]})
    puts JSON.generate(type: 'agent_settled')
    $stdin.read
  RUBY

  def test_protocol_asks_with_our_words_and_takes_corrections
    fake(ASKING_PI)
    Open3.popen3(*@command, "write it", "--protocol") do |input, output, _, child|
      Timeout.timeout(10) do
        assert_equal({ "type" => "step", "text" => 'Act: {"type":"ask"}' }, JSON.parse(output.gets))
        ask = JSON.parse(output.gets)
        assert_equal({ "type" => "ask", "id" => 1, "question" => "Let the agent do this in Notes?",
                       "detail" => "Click “Send”" }, ask)
        input.puts JSON.generate(type: "answer", id: 2, yes: true) # not the question asked: ignored
        input.puts JSON.generate(type: "answer", id: 1, yes: true)
        input.puts JSON.generate(type: "hold")
        input.puts JSON.generate(type: "say", text: "no, the second one")
        done = JSON.parse(output.gets)
        assert_equal "done", done["type"]
        assert_equal '{"type":"ask","id":9,"question":"Delete?"}', done["text"]
        assert_predicate child.value, :success?
      end
    end
    log = File.readlines("#{@fake}.log").map { JSON.parse(_1) }
    assert_equal %w[asks 1], log[0]
    # pi's own confirm with nothing the guard wrote is never put to the user.
    assert_equal({ "type" => "extension_ui_response", "id" => "x0", "cancelled" => true }, log[1])
    assert_equal({ "type" => "extension_ui_response", "id" => "x1", "confirmed" => true }, log[2])
    assert_equal %w[approved abc], log[3]
    assert_equal "steer", log[4]["type"]
    assert_includes log[4]["message"], "no, the second one"
    assert_equal ["said", "\nno, the second one", false], log[5]
  end

  def test_an_unanswered_question_is_a_no_and_its_wait_does_not_count
    fake(<<~RUBY)
      $stdin.gets
      File.write(File.join(ENV['WRANGLE_AGENT_DIR'], 'pending.json'), JSON.generate(question: 'q', detail: 'd', digest: 'abc'))
      puts JSON.generate(type: 'extension_ui_request', id: 'x1', method: 'confirm', title: 't', message: 'm')
      File.write(__FILE__ + '.reply', $stdin.gets)
      File.write(__FILE__ + '.approved', File.exist?(File.join(ENV['WRANGLE_AGENT_DIR'], 'approved')).to_s)
      puts JSON.generate(type: 'message_end', message: {role: 'assistant', content: [{type: 'text', text: 'ok'}]})
      puts JSON.generate(type: 'agent_settled')
    RUBY
    reader, app = IO.pipe
    command = Wrangle::AgentCommand.new(binary: @fake, limit: 0.3, wait: 0.6, input: reader,
                                        front: -> { %w[Notes com.apple.Notes] })
    out, = capture_io { assert_equal 0, command.run(["test", "--protocol"]) }
    assert_equal "ask", JSON.parse(out.lines.first)["type"]
    assert_equal({ "type" => "extension_ui_response", "id" => "x1", "confirmed" => false },
                 JSON.parse(File.read("#{@fake}.reply")))
    assert_equal "false", File.read("#{@fake}.approved")
    app.close
  end

  def bare_command(**)
    command = Wrangle::AgentCommand.new(binary: @fake, front: -> { %w[Notes com.apple.Notes] }, **)
    sent = []
    command.instance_variable_set(:@dir, @dir)
    command.instance_variable_set(:@asks, true)
    command.define_singleton_method(:to_pi) { sent << _1 }
    [command, sent]
  end

  # A question that comes while the user speaks a correction is a no, never a panel that loses the correction.
  def test_no_question_while_a_correction_is_spoken
    File.write(File.join(@dir, "pending.json"), JSON.generate(question: "q", detail: "d", digest: "abc"))
    command, sent = bare_command
    command.send(:hold, true)
    out, = capture_io { command.send(:ui_request, { "id" => "x1", "method" => "confirm" }) }
    assert_empty out
    assert_equal [{ type: "extension_ui_response", id: "x1", cancelled: true }], sent
    assert_nil command.instance_variable_get(:@asked)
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
      File.write(File.join(ENV['WRANGLE_AGENT_DIR'], 'pending.json'), JSON.generate(question: 'q', detail: 'd', digest: 'abc'))
      puts JSON.generate(type: 'extension_ui_request', id: 'x1', method: 'confirm', title: 't', message: 'm')
      File.write(__FILE__ + '.reply', $stdin.gets)
      puts JSON.generate(type: 'message_end', message: {role: 'assistant', content: [{type: 'text', text: 'ok'}]})
      puts JSON.generate(type: 'agent_settled')
    RUBY
    reader, writer = IO.pipe
    reader.define_singleton_method(:tty?) { true }
    writer.puts "y"
    command = Wrangle::AgentCommand.new(binary: @fake, limit: 3, wait: 0.6, input: reader,
                                        front: -> { %w[Notes com.apple.Notes] })
    capture_io { command.run(["test"]) }
    assert_equal({ "type" => "extension_ui_response", "id" => "x1", "confirmed" => false },
                 JSON.parse(File.read("#{@fake}.reply")))
  ensure
    command&.instance_variable_get(:@terminal_reader)&.kill
    [reader, writer].each { _1&.close }
  end
end
