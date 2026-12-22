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
      File.write(__FILE__ + '.args', JSON.generate([ARGV, ENV.values_at('WRANGLE_AGENT_SCRIPT','WRANGLE_AGENT_RUBY',
                                                                       'WRANGLE_AGENT_REQUEST'), pins]))
      puts JSON.generate(type: 'tool_execution_start', toolName: 'screen')
      puts JSON.generate(type: 'tool_execution_start', toolName: 'act', args: {request: "type a\nb"})
      puts JSON.generate(type: 'message_end', message: {role: 'assistant', content: [{type: 'text', text: 'Done.'}]})
    RUBY
    ["@file", "--extension bad"].each do |request|
      output, status = Open3.capture2e(*@command, request, "--model", "test/model", "--app", "notes")
      assert_predicate status, :success?, output
      assert_equal "Looking…\nAct: type a b\nDone.\n", output
      args, env, pins = JSON.parse(File.read("#{@fake}.args"))
      assert_equal [Wrangle::AgentCommand::EXE, RbConfig.ruby, request], env
      assert_equal "Notes\tcom.apple.Notes\n", pins
      assert_equal ["--model", "test/model", "--", "Spoken request: #{request}"], args.last(4)
      %w[--no-extensions --no-mcp --no-builtin-tools --no-context-files --no-session --no-skills].each do |arg|
        assert_includes args, arg
      end
      assert_equal "screen,act", args[args.index("--tools") + 1]
      assert_equal Wrangle::AgentCommand::EXTENSION, args[args.index("-e") + 1]
    end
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
end
