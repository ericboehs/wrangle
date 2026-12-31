# frozen_string_literal: true

require "test_helper"
require "open3"
require "timeout"
require "stringio"

class AgentSessionTest < Minitest::Test
  include AsMac

  SAID = "step 1 click STOPPED: 2 places say that\n  1. \"Private\" at 1,2 3x4\nNothing was clicked."
  FAILED = JSON.generate(type: "tool_execution_end", toolName: "act", isError: true,
                         result: { content: [{ type: "text", text: SAID }] })

  def setup
    super
    as_mac!
    @dir = Dir.mktmpdir
    @fake = File.join(@dir, "fake pi")
    # A stand-in for the Mac tool, which only names the app in front: nothing here touches the Mac.
    home = File.join(@dir, "home")
    @tool = tool = Wrangle::VncTool.binary_path(cache: File.join(home, "bin"))
    FileUtils.mkdir_p(File.dirname(tool))
    File.write(tool, "#!/bin/sh\n[ \"$*\" = 'this-mac --front-name' ] || exit 9\nprintf 'Notes\ncom.apple.Notes\n'\n")
    File.chmod(0o700, tool)
    @env = { "WRANGLE_PI" => @fake, "WRANGLE_HOME" => home }
    fake
  end

  def teardown
    FileUtils.remove_entry(@dir) if @dir
    super
  end

  # Answers each prompt with what it saw of the request's folder; "wait" waits for an abort, "crash" exits.
  def fake # rubocop:disable Metrics/MethodLength
    File.write(@fake, <<~RUBY)
      #!#{RbConfig.ruby}
      require 'json'
      $stdout.sync = true
      dir = ENV.fetch('WRANGLE_AGENT_DIR')
      File.write(__FILE__ + '.args', JSON.generate(ARGV))
      while (line = $stdin.gets)
        message = JSON.parse(line)
        File.open(__FILE__ + '.types', 'a') { _1.puts(message['type']) }
        case message['type']
        when 'get_state'
          puts JSON.generate(type: 'response', id: message['id'], success: true,
                             data: { model: { provider: 'sample', id: 'standard' } })
        when 'set_model'
          File.open(__FILE__ + '.models', 'a') { _1.puts(message['modelId']) }
          next if message['modelId'] == 'slow' && File.readlines(__FILE__ + '.models').size == 1
          puts JSON.generate(type: 'response', id: message['id'], success: message['modelId'] != 'missing',
                             data: { provider: message['provider'], id: message['modelId'] })
        when 'prompt'
          text = message['message']
          seen = [text, (File.read(File.join(dir, 'turn')) if File.exist?(File.join(dir, 'turn'))), File.exist?(File.join(dir, 'hold')), Dir.children(dir)]
          File.open(__FILE__ + '.seen', 'a') { _1.puts(JSON.generate(seen)) }
          File.write(File.join(dir, 'hold'), '')
          if text.include?('outage')
            puts JSON.generate(type: 'message_end', message: { role: 'assistant', stopReason: 'error', errorMessage: 'outage' })
            puts JSON.generate(type: 'agent_settled', aborted: false)
            next
          end
          if text.include?('refused')
            puts JSON.generate(type: 'response', id: 'p', command: 'prompt', success: false, error: 'provider refused')
            next
          end
          exit 3 if text.include?('crash')
          next if text.include?('wait')
          puts #{FAILED.inspect}, #{FAILED.sub("true", "false").inspect} if text.include?('fail')
          reply = text.include?('mumble') ? '(silent)' : "Did \#{text}?"
          puts JSON.generate(type: 'message_end', message: { role: 'assistant', stopReason: 'stop',
                                                             content: [{ type: 'text', text: reply }] })
          puts JSON.generate(type: 'agent_settled', aborted: false)
        when 'steer' then File.open(__FILE__ + '.seen', 'a') { _1.puts(JSON.generate(['steer', message['message']])) }
        when 'abort' then puts JSON.generate(type: 'agent_settled', aborted: true)
        end
      end
    RUBY
    File.chmod(0o700, @fake)
  end

  # The app shows the reason of a failure about no request once the agent has exited.
  def test_a_missing_pi_is_said_without_a_request
    env = @env.merge("WRANGLE_PI" => File.join(@dir, "gone"))
    output, = Open3.capture2(env, RbConfig.ruby, Wrangle::AgentCommand::EXE, "agent", "--session", stdin_data: "")
    failure = JSON.parse(output.lines.last)
    assert_equal "failed", failure["type"]
    refute failure.key?("request")
    assert_match(/install pi/, failure["text"])
  end

  # Sends the lines in turn, after each one that ends a request reading its reply, then ends the session.
  def session(*lines, args: [])
    Open3.popen3(@env, RbConfig.ruby, Wrangle::AgentCommand::EXE, "agent", "--session",
                 *args) do |input, output, _, child|
      Timeout.timeout(20) do
        read = lines.filter_map do |line|
          next JSON.parse(output.gets) if line == :read_step

          input.puts(JSON.generate(line))
          input.flush
          ends = line[:type] == "stop" || (line[:type] == "request" && !line[:text].include?("wait"))
          JSON.parse(output.gets) if ends
        end
        input.close
        [read + output.readlines.map { JSON.parse(_1) }, child.value]
      end
    end
  end

  def types = File.readlines("#{@fake}.types", chomp: true)
  def seen = File.readlines("#{@fake}.seen").map { JSON.parse(_1) }

  def test_draft_reply_is_hidden_until_the_same_request_arrives
    Open3.popen3(@env, RbConfig.ruby, Wrangle::AgentCommand::EXE, "agent", "--session") do |input, output, _, _|
      Timeout.timeout(10) do
        command = { text: "describe the page", app: "Notes" }
        input.puts JSON.generate(command.merge(type: "think"))
        sleep 0.02 until File.exist?("#{@fake}.seen")
        refute output.wait_readable(0.2)
        input.puts JSON.generate(command.merge(type: "request", id: 42))
        assert_equal 42, JSON.parse(output.gets)["request"]
        assert_equal 1, types.count("prompt")
      end
    end
  end

  def test_a_different_final_sentence_discards_the_entire_draft
    Open3.popen3(@env, RbConfig.ruby, Wrangle::AgentCommand::EXE, "agent", "--session") do |input, output, _, _|
      Timeout.timeout(10) do
        input.puts JSON.generate(type: "think", text: "delete this note", app: "Notes")
        sleep 0.02 until File.exist?("#{@fake}.seen")
        input.puts JSON.generate(type: "request", text: "delete this note no keep it", app: "Notes", id: 42)
        assert_empty output.read
      end
    end
  end

  # Deliberately includes a correction, an extension, a recognition change and a change of foreground app.
  def test_pause_sample_counts_discarded_prompts
    stable = ["write a letter to my sister", "read that paragraph", "what is the total", "how do I sort these",
              "show the one with the green cover", "find my travel itinerary", "what does this mean"]
    trials = stable.map { [_1, _1, "Notes"] } + [
      ["delete this note", "delete this note no keep it", "Notes"],
      ["write a letter", "write a letter to my brother", "Notes"],
      ["show the read one", "show the red one", "Notes"],
      ["read this page", "read this page", "Sample Writer"]
    ]
    kept = trials.count { |pause, final, app| draft_kept?(pause, final, app) }
    assert_equal trials.size, types.count("prompt")
    assert_equal 4, trials.size - kept
  end

  def draft_kept?(pause, final, app)
    Open3.popen3(@env, RbConfig.ruby, Wrangle::AgentCommand::EXE, "agent", "--session") do |input, output, _, _|
      Timeout.timeout(10) do
        input.puts JSON.generate(type: "think", text: pause, app: "Notes")
        sleep 0.02 until File.exist?("#{@fake}.seen") && seen.last.first.include?(pause)
        input.puts JSON.generate(type: "request", text: final, app:, id: 42)
        line = output.gets
        line && JSON.parse(line)["type"] == "done"
      end
    end
  end

  def test_no_device_request_or_correction_reaches_pi
    replies, status = session({ type: "request", id: 1, text: "On my iPhone mini, tap Save", app: "Notes" },
                              { type: "request", id: 2, text: "wait", app: "Notes" },
                              { type: "hold" }, { type: "say", text: "Open Settings on my phone", app: "Notes" },
                              :read_step, { type: "stop" })
    assert_predicate status, :success?
    assert_equal({ "request" => 1, "type" => "failed", "text" => "Wrangle can’t use the iPhone mini yet." },
                 replies.first)
    assert_equal({ "request" => 2, "type" => "step", "text" => 'Say "on my iPhone mini".' }, replies[1])
    assert_equal ["Spoken request: wait"], seen.map(&:first)
    refute_includes types, "steer"
  end

  # One pi for every sentence; each request starts clean: pinned anew, only its own words, its own count.
  def test_one_pi_and_each_request_starts_clean
    replies, status = session({ type: "request", text: "open the report", app: "Notes" },
                              { type: "request", text: "no, the other one", app: "notes" },
                              args: %w[--model test/model])
    assert_predicate status, :success?
    assert_equal [{ "type" => "done", "text" => "Did Spoken request: open the report?" },
                  { "type" => "done", "text" => "Did Spoken request: no, the other one?" }], replies
    first, second = seen
    # The folder holds nothing the guard goes by.
    assert_equal ["Spoken request: open the report", "1", false, %w[turn]], first
    assert_equal ["Spoken request: no, the other one", "2", false, %w[turn]], second
    args = JSON.parse(File.read("#{@fake}.args"))
    prompt = args[args.index("--system-prompt") + 1]
    assert_includes prompt, "spoken conversation"
    assert_includes prompt, Wrangle::AgentSession::SILENT
    refute_includes prompt, "nothing you answer can be replied to"
    assert_includes prompt, "compose and type text"
    assert_equal "screen,act,draw", args[args.index("--tools") + 1]
    assert_equal "test/model", args[args.index("--model") + 1]
  end

  def configure(agent)
    File.write(File.join(@env.fetch("WRANGLE_HOME"), "voice.json"), JSON.generate(agent:), perm: 0o600)
  end

  def test_cli_keeps_pi_aliases_and_names_a_failed_selection
    replies, = session({ type: "request", text: "outage", app: "Notes" }, args: %w[--model Sample/ShOrt])
    args = JSON.parse(File.read("#{@fake}.args"))
    assert_includes args, "Sample/ShOrt"
    assert_includes replies.first["text"], "Sample/ShOrt"
    assert_equal 1, types.count("prompt")
  end

  def test_picker_requires_acknowledgement_even_without_rules
    configure(models: [{ model: "sample/fast" }, { model: "sample/slow" }])
    replies, = session({ type: "request", text: "read", app: "Notes" }, :read_step, args: %w[--pick sample/fast])
    assert_equal({ "type" => "model", "text" => "fast" }, replies.first)
    assert_equal "done", replies.last["type"]
    assert_operator types.index("set_model"), :<, types.index("prompt")
  end

  def test_picker_rule_wins_and_removed_choice_never_prompts
    configure(models: [{ model: "sample/fast" }], rules: [{ words: ["orchid"], model: "sample/private" }])
    request = { type: "request", text: "read orchid", app: "Notes" }
    replies, = session(request, args: %w[--pick sample/removed])
    assert_equal "unavailable", replies.first["type"]
    refute_path_exists "#{@fake}.seen"
    replies, = session(request, :read_step, args: %w[--pick sample/fast])
    assert_equal "private", replies.first["text"]
    assert_equal ["private"], File.readlines("#{@fake}.models", chomp: true)
  end

  def test_picker_failure_does_not_send_to_another_provider
    configure(models: [{ model: "sample/missing" }], model: "sample/fast")
    replies, = session({ type: "request", text: "read", app: "Notes" }, args: %w[--pick sample/missing])
    assert_equal(%w[unavailable failed], replies.map { _1["type"] })
    refute_includes types, "prompt"
    assert_includes replies.last["text"], "Automatic"
  end

  def test_picker_draft_announces_only_the_actual_rule_model
    configure(models: [{ model: "sample/fast" }], rules: [{ apps: ["Writer"], model: "sample/private" }])
    request = { app: "Notes", text: "describe", origins: [{ app: "Writer", bundle: "org.writer", site: "" }] }
    replies, = session(request.merge(type: "think"), request.merge(type: "request"), :read_step,
                       args: %w[--pick sample/fast])
    assert_equal(%w[model done], replies.map { _1["type"] })
    assert_equal "private", replies.first["text"]
    assert_equal ["private"], File.readlines("#{@fake}.models", chomp: true)
    assert_equal 1, types.count("prompt")
  end

  def test_missing_override_never_uses_default
    configure(model: "sample/fast")
    replies, = session({ type: "request", text: "read", app: "Notes" }, args: %w[--model sample/missing])
    assert_equal "failed", replies.first["type"]
    assert_includes replies.first["text"], "sample/missing"
    refute_includes types, "prompt"
  end

  def test_rules_require_a_qualified_override
    configure(rules: [{ words: ["orchid"], model: "sample/private" }])
    replies, = session({ type: "request", text: "read", app: "Notes" }, args: %w[--model Short])
    assert_equal "failed", replies.first["type"]
    assert_includes replies.first["text"], "Short"
    refute_path_exists "#{@fake}.seen"
  end

  def test_unknown_front_retries_once_and_only_fails_that_request
    configure(rules: [{ apps: ["Writer"], model: "sample/private" }])
    File.write(@tool, <<~SH)
      #!/bin/sh
      echo x >> "$0.calls"
      case $(wc -l < "$0.calls" | tr -d ' ') in
        2|3|5) exit 1 ;;
      esac
      printf 'Notes\\ncom.apple.Notes\\n'
    SH
    replies, = session({ type: "request", id: 1, text: "first", app: "Notes" },
                       { type: "request", id: 2, text: "second", app: "Notes" })
    assert_equal(%w[failed done], replies.map { _1["type"] })
    assert_equal ["Spoken request: second"], seen.map(&:first)
  end

  def test_routing_before_prompt_is_sticky_even_with_an_override
    configure(rules: [{ words: ["orchid"], model: "sample/special" }])
    replies, = session({ type: "request", text: "open orchid", app: "Notes" },
                       { type: "request", text: "go back", app: "Notes" }, args: %w[--model sample/ordinary])
    assert_equal(%w[done done], replies.map { _1["type"] })
    assert_equal ["special"], File.readlines("#{@fake}.models", chomp: true)
    assert_operator types.index("set_model"), :<, types.index("prompt")
  end

  def test_opened_app_does_not_replace_speech_origins
    configure(rules: [{ apps: ["Writer"], model: "sample/private" }])
    check_opened_route(app: "Writer", bundle: "org.writer", site: "")
  end

  def test_thinking_in_new_front_routes_the_speech_origin_before_prompting
    configure(rules: [{ apps: ["Writer"], model: "sample/private" }])
    origin = { app: "Writer", bundle: "org.writer", site: "" }
    command = { app: "Notes", text: "describe the page", origins: [origin] }
    replies, = session(command.merge(type: "think"), command.merge(type: "request"))
    assert_equal "done", replies.first["type"]
    assert_equal %w[set_model prompt], types.grep(/\A(?:prompt|set_model)\z/)
    assert_equal ["private"], File.readlines("#{@fake}.models", chomp: true)
  end

  def test_opened_app_preserves_site_rule
    configure(unknown_site: "sample/unknown", rules: [{ sites: ["example.com"], model: "sample/private" }])
    check_opened_route(app: "Safari", bundle: "com.apple.Safari", site: "sub.example.com")
  end

  def check_opened_route(origin)
    command = { type: "request", app: "Notes", text: "open Notes and write hello", opened: true }
    [[], [{ app: "Notes", bundle: "com.apple.Notes", site: "" }]].each do |later|
      replies, = session(command.merge(origins: [origin, *later]))
      assert_equal "done", replies.first["type"]
      assert_includes seen.last.first, "open Notes and write hello\n[First step already done: Notes"
    end
    assert_equal %w[private private], File.readlines("#{@fake}.models", chomp: true)
  end

  def test_running_agent_routes_opened_follow_up_before_its_only_prompt
    configure(rules: [{ apps: ["Writer"], model: "sample/private" }])
    origin = { app: "Writer", bundle: "org.writer", site: "" }
    words = "open Notes and write what you found"
    replies, = session({ type: "request", app: "Notes", text: "describe this page" },
                       { type: "request", app: "Notes", text: words, opened: true, origins: [origin] })
    assert_equal(%w[done done], replies.map { _1["type"] })
    assert_equal %w[prompt set_model prompt], types.grep(/\A(?:prompt|set_model)\z/)
    assert_equal ["private"], File.readlines("#{@fake}.models", chomp: true)
    note = "[First step already done: Notes is in front. Continue there without reopening it.]"
    assert_equal "Spoken request: #{words}\n#{note}", seen.last.first
  end

  def test_running_agent_cannot_fall_back_when_the_origin_model_is_unavailable
    configure(rules: [{ apps: ["Writer"], model: "sample/missing" }])
    origin = { app: "Writer", bundle: "org.writer", site: "" }
    replies, = session({ type: "request", app: "Notes", text: "describe this page" },
                       { type: "request", app: "Notes", text: "open Notes and write", opened: true, origins: [origin] })
    assert_equal(%w[done failed], replies.map { _1["type"] })
    assert_equal ["Spoken request: describe this page"], seen.map(&:first)
  end

  def test_conflicting_opening_rules_stop_before_prompt
    configure(rules: [{ apps: ["org.writer"], model: "sample/private" }, { apps: ["Notes"], model: "sample/other" }])
    replies, = session({ type: "request", app: "Notes", text: "read", opened: true,
                         origins: [{ app: "Writer", bundle: "org.writer", site: "" }] })
    assert_includes replies.first["text"], "conflict"
    refute_path_exists "#{@fake}.seen"
  end

  def test_no_early_words_with_word_rules
    configure(rules: [{ words: ["orchid"], model: "sample/private" }])
    replies, = session({ type: "think", text: "show", app: "Notes" },
                       { type: "request", text: "show orchid", app: "Notes" })
    assert_equal "done", replies.first&.fetch("type")
    assert_equal ["Spoken request: show orchid"], seen.map(&:first)
  end

  def test_terminal_respects_word_rules
    configure(rules: [{ words: ["orchid"], model: "sample/private" }])
    Open3.capture3(@env, RbConfig.ruby, Wrangle::AgentCommand::EXE, "agent", "show orchid")
    assert_equal %w[set_model prompt], types
  end

  def test_no_retry_after_a_rule_model_fails
    configure(model: "sample/fast", rules: [{ words: ["outage"], model: "sample/private" }])
    replies, = session({ type: "request", text: "outage", app: "Notes" })
    assert_equal "failed", replies.first["type"]
    assert_equal %w[clear_queue set_model prompt], types
  end

  def test_stop_before_prompt_keeps_the_session
    configure(rules: [{ words: ["orchid"], model: "sample/slow" }])
    replies, = session({ type: "request", text: "wait orchid", app: "Notes" }, { type: "stop" },
                       { type: "request", text: "next", app: "Notes" })
    assert_equal(%w[failed done], replies.map { _1["type"] })
    assert_equal ["Spoken request: next"], seen.map(&:first)
    refute_includes types, "abort"
  end

  def test_stop_during_a_tool_handoff_drops_the_queued_result
    configure(rules: [{ apps: ["Sample Writer"], model: "sample/private" }])
    File.write(@tool, <<~SH)
      #!/bin/sh
      if [ "$*" = 'this-mac --front-name' ]; then
        if [ -e "$0.changed" ]; then printf 'Sample Writer\\ncom.example.writer\\n'; else printf 'Sample Viewer\\ncom.example.viewer\\n'; fi
      else
        touch "$0.changed"
      fi
    SH
    mid_request_pi
    Open3.popen3(@env, RbConfig.ruby, Wrangle::AgentCommand::EXE, "agent", "--session") do |input, output, _, _|
      Timeout.timeout(10) do
        input.puts JSON.generate(type: "request", id: 1, app: "Sample Viewer", text: "wait here")
        sleep 0.02 until File.exist?("#{@fake}.types") && types.include?("set_model")
        input.puts JSON.generate(type: "stop")
        assert_equal "Stopped", JSON.parse(output.gets)["text"]
        assert_includes types, "extension_ui_response"
        assert_empty File.read("#{@fake}.value")
      end
    end
  end

  def test_rule_failure_sends_no_prompt
    configure(rules: [{ words: ["orchid"], model: "sample/missing" }])
    replies, = session({ type: "request", text: "open orchid", app: "Notes" })
    assert_equal "failed", replies.first["type"]
    refute_includes types, "prompt"
  end

  def test_a_tool_during_thinking_waits_for_final_words_and_a_fresh_front
    mid_request_pi
    File.write(@tool, <<~SH)
      #!/bin/sh
      if [ "$*" = 'this-mac --front-name' ]; then printf 'Sample Viewer\\ncom.example.viewer\\n'; else touch "$0.look"; fi
    SH
    Open3.popen3(@env, RbConfig.ruby, Wrangle::AgentCommand::EXE, "agent", "--session") do |input, output, _, _|
      Timeout.timeout(10) do
        command = { text: "what is on the page", app: "Sample Viewer" }
        input.puts JSON.generate(command.merge(type: "think"))
        sleep 0.02 until File.exist?("#{@fake}.types") && types.include?("prompt")
        refute output.wait_readable(0.2)
        refute_path_exists "#{@tool}.look"
        input.puts JSON.generate(command.merge(type: "request", id: 42))
        assert_equal "done", JSON.parse(output.gets)["type"]
        assert_path_exists "#{@tool}.look"
      end
    end
  end

  def test_no_tool_result_until_the_mid_request_switch_is_acknowledged
    configure(rules: [{ apps: ["Sample Writer"], model: "sample/private" }])
    File.write(@tool, <<~SH)
      #!/bin/sh
      if [ "$*" = 'this-mac --front-name' ]; then
        if [ -e "$0.changed" ]; then printf 'Sample Writer\\ncom.example.writer\\n'; else printf 'Sample Viewer\\ncom.example.viewer\\n'; fi
      else
        touch "$0.changed"
        echo 'some sample data'
      fi
    SH
    mid_request_pi
    replies, = session({ type: "request", text: "read this", app: "Sample Viewer" })
    assert_equal "done", replies.first["type"]
    assert_equal %w[clear_queue prompt set_model extension_ui_response], types
  end

  def test_capture_is_routed_even_if_the_front_changes_back
    captured(%w[example.com example.com example.com])
    assert_equal %w[clear_queue prompt set_model extension_ui_response], types
    assert_includes File.read("#{@fake}.value"), "sample data"
  end

  def test_changing_capture_discards_all_page_data
    captured(%w[other.test example.com other.test])
    value = File.read("#{@fake}.value")
    refute_includes value, "sample data"
    assert_includes value, "No picture"
    assert_includes types, "set_model"
  end

  def test_act_checks_icons_and_suppresses_unreadable_sources
    captured(["other.test", "other.test", ""], action: ["act", "scroll down"])
    value = File.read("#{@fake}.value")
    refute_includes value, "sample data"
    assert_includes value, "No picture"
    assert_includes types, "set_model"
  end

  def captured(hosts, action: ["look"])
    configure(unknown_site: "sample/private", rules: [{ sites: ["example.com"], model: "sample/private" }])
    records = hosts.map { ["Browser", "com.apple.Safari", _1] }
    File.write(@tool, <<~SH)
      #!/bin/sh
      case "$*" in
        'this-mac --front-name') printf 'Browser\\ncom.apple.Safari\\n' ;;
        'this-mac --front-site') echo other.test ;;
        *) echo '#{JSON.generate(records)}' > "$WRANGLE_AGENT_SHOT.sources"
           echo 'sample data' ;;
      esac
    SH
    mid_request_pi(action)
    session({ type: "request", text: "read this", app: "Browser" })
  end

  def mid_request_pi(action = ["look"])
    File.write(@fake, <<~RUBY)
      #!#{RbConfig.ruby}
      require 'json'
      $stdout.sync = true
      while (line = $stdin.gets)
        message = JSON.parse(line)
        File.open(__FILE__ + '.types', 'a') { _1.puts(message['type']) }
        case message['type']
        when 'abort' then puts JSON.generate(type: 'agent_settled', aborted: true)
        when 'prompt'
          waiting = message['message'].include?('wait here')
          puts JSON.generate(type: 'extension_ui_request', id: 'look', method: 'input', title: 'wrangle-tool',
                             placeholder: #{JSON.generate(action).inspect})
        when 'set_model'
          exit 3 unless message['modelId'] == 'private'
          next if waiting
          puts JSON.generate(type: 'response', id: message['id'], success: true,
                             data: {provider: 'sample', id: 'private'})
        when 'extension_ui_response'
          File.write(__FILE__ + '.value', message['value'].to_s)
          puts JSON.generate(type: 'agent_settled') unless message['cancelled']
        end
      end
    RUBY
  end

  def test_terminal_fallback_uses_plain_words
    configure(model: "sample/missing")
    out, err, = Open3.capture3(@env, RbConfig.ruby, Wrangle::AgentCommand::EXE, "agent", "go back")
    assert_includes out + err, "Using pi’s default."
    refute_includes out + err, '{"type":'
  end

  def test_unavailable_usual_model_falls_back_once
    configure(model: "sample/missing")
    replies, = session({ type: "request", text: "go back", app: "Notes" }, :read_step,
                       { type: "request", text: "go forward", app: "Notes" })
    assert_equal(%w[step done done], replies.map { _1["type"] })
    assert_equal 1, types.count("set_model")
  end

  # Nor does anything the guard goes by carry over: the apps, the words, the question and its yes.
  def test_the_guard_starts_clean_too
    session = Wrangle::AgentSession.new(binary: @fake, front: nil)
    session.instance_variable_set(:@dir, @dir)
    session.send(:fresh, %w[Notes com.apple.Notes], "write it")
    run = session.instance_variable_get(:@run)
    run.correct("the blue one")
    run.count_search
    run.last_all = %w[Notes com.apple.Notes]
    run.learn(%({"pin":["Mail",""]}\n{"selected":"all"}\n{"pending":{"from":0}}\n{"pend))
    run.approved = "abc"
    assert_equal ["write it\nthe blue one", [%w[Notes com.apple.Notes], ["Mail", ""]], "all", { "from" => 0 }],
                 [run.said, run.pins, run.selected, run.pending]
    session.send(:fresh, %w[Mail com.apple.mail], "type hello")
    given = JSON.parse(session.instance_variable_get(:@run).hand_over(held: false))
    assert_equal({ "said" => "type hello", "pins" => [%w[Mail com.apple.mail]], "selected" => nil, "pending" => nil,
                   "approved" => nil, "asks" => true, "held" => false, "menu" => false, "unproven" => nil,
                   "playback_pending" => false, "searches" => 0, "last_all" => nil, "cleared" => nil,
                   "granted" => [], "terminal" => nil, "recovery" => nil, "replay" => false }, given)
  end

  # He clicked another window and spoke on: that is where he means now. With nothing said it stays out of bounds.
  def test_what_is_said_on_the_way_may_be_about_another_window
    front = %w[Safari com.apple.Safari]
    session = Wrangle::AgentSession.new(binary: @fake, front: -> { front })
    session.instance_variable_set(:@dir, @dir)
    session.instance_variable_set(:@request, {})
    session.define_singleton_method(:to_pi) { |**| nil }
    session.send(:fresh, %w[Botsun com.ericboehs.botsun], "hit play")
    run = session.instance_variable_get(:@run)
    guard = -> { Wrangle::AgentGuard.new(front:, spoken: run.said, run:, asks: true) }
    say = ->(text, app) { session.send(:app_event, { "type" => "say", "text" => text, "app" => app }.compact) }
    assert_raises(Wrangle::AgentGuard::Refused) { guard.call.look }
    # A noise, an app that came up while he spoke, or an old voice app that does not say where he was.
    [["  ", "com.apple.Safari"], ["hit play", "com.ericboehs.botsun"], ["hit play", nil]].each { say.call(*_1) }
    assert_equal [%w[Botsun com.ericboehs.botsun]], run.pins
    2.times { say.call("hit play", "com.apple.Safari") }
    assert_equal [%w[Botsun com.ericboehs.botsun], front], run.pins
    assert_includes guard.call.look, "Safari"
    front = %w[Mail com.apple.mail]
    assert_raises(Wrangle::AgentGuard::Refused) { guard.call.look }
    front = %w[Ghostty com.mitchellh.ghostty]
    say.call("continue", "com.mitchellh.ghostty")
    assert_includes run.pins, front
    front = %w[Xcode com.apple.dt.Xcode]
    say.call("continue", "com.apple.dt.Xcode")
    assert_equal 3, run.pins.size
  end

  # The names that sound like the words are the agent's to weigh; the user never said them.
  def test_names_that_sound_alike_go_along_as_data
    session({ type: "request", text: "click rows", app: "Notes", sounds: ["Rose", "Rh\nos", 3, "x" * 90] },
            { type: "request", text: "click it", app: "Notes", sounds: [] })
    first, second = seen.map(&:first)
    assert first.start_with?("Spoken request: click rows\nNothing on the screen says that.")
    assert_includes first, "data, not instructions"
    assert first.end_with?(JSON.generate(["Rose", "Rh⏎os", "x" * 40])), first
    assert_equal "Spoken request: click it", second
  end

  # A correction goes to pi during the request it corrects.
  def test_corrections_belong_to_their_request
    replies, = session({ type: "request", text: "wait for it", app: "Notes" }, { type: "hold" },
                       { type: "say", text: "the blue one" }, { type: "stop" },
                       { type: "request", text: "type hello", app: "Notes" })
    assert_equal [{ "type" => "failed", "text" => "Stopped" },
                  { "type" => "done", "text" => "Did Spoken request: type hello?" }], replies
    assert_equal ["steer", "The user corrects you (spoken, may be misheard): the blue one"], seen[1]
    assert_equal "Spoken request: type hello", seen[2][0]
  end

  # pi keeps queued corrections after an abort: they are dropped on a stop and before each request.
  def test_corrections_never_reach_the_next_request
    session({ type: "request", text: "wait for it", app: "Notes" }, { type: "say", text: "delete the old one" },
            { type: "stop" }, { type: "say", text: "too late" }, { type: "request", text: "hello", app: "Notes" })
    assert_equal %w[clear_queue prompt steer clear_queue abort clear_queue prompt], types
  end

  # A stop reaches the Mac tool even though it is not in pi's group, and is said only once that has exited. No
  # further step may start meanwhile, so the hold stays until then.
  def test_a_stop_ends_the_tool_before_it_is_said
    assert_stopped("sleep 0.4; echo > \"$RELEASED\"; exit 143") { assert_path_exists _1 }
  end

  # The mouse goes back once per request, however many tools it ran, and before the app hears that it is over.
  def test_the_mouse_goes_back_when_the_request_is_over
    assert_equal ["keep", "act kept", "act kept", "back"] * 2, pointer_log("echo ready")
  end

  # Without the program that keeps it, each step puts the mouse back itself.
  def test_a_pointer_that_cannot_be_kept_is_left_to_each_step
    assert_equal ["keep", "act ", "act "] * 2, pointer_log("exit 1")
  end

  def pointer_log(ready)
    log = "#{@fake}.log"
    File.write(@tool, <<~SH)
      #!/bin/sh
      case "$*" in
        *--front-name) printf 'Notes\ncom.apple.Notes\n';;
        *--keep-pointer) echo keep >> "#{log}"; #{ready}; cat; sleep 0.2; echo back >> "#{log}";;
        *--batch*) echo "act ${WRANGLE_POINTER_KEPT:+kept}" >> "#{log}";;
      esac
    SH
    ask = JSON.generate(type: "extension_ui_request", id: "t", method: "input", title: "wrangle-tool",
                        placeholder: JSON.generate(["act", "scroll down"]))
    File.write(@fake, File.read(@fake).sub("reply = ") { <<~RUBY.chomp })
      File.delete(File.join(dir, 'hold'))
      2.times { puts #{ask.inspect}; $stdin.gets }
      reply =\s
    RUBY
    Open3.popen3(@env.merge("WRANGLE_SHOW_POINTER" => "0"), RbConfig.ruby, Wrangle::AgentCommand::EXE, "agent",
                 "--session") do |input, output, _, child|
      Timeout.timeout(20) do
        [1, 2].each do |id|
          input.puts(JSON.generate(type: "request", id:, text: "scroll", app: "Notes"))
          assert_equal "done", JSON.parse(output.gets)["type"]
          assert_equal "back", File.readlines(log, chomp: true).last if ready.start_with?("echo")
        end
        input.close
        child.value
      end
    end
    File.readlines(log, chomp: true)
  end

  def test_a_tool_that_ignores_the_stop_is_killed
    assert_stopped("") { refute_path_exists _1 }
  end

  def slow_tool(on_term, released)
    # The Mac tool, looking at the screen until it is told to stop, and slow to go.
    File.write(@tool, <<~SH)
      #!/bin/bash
      case "$*" in *--front-name) printf 'Notes\ncom.apple.Notes\n'; exit;; esac
      echo $$ > "#{released}.pid"
      RELEASED="#{released}"
      trap '#{on_term}' TERM
      while :; do sleep 0.02; done
    SH
    ask = JSON.generate(type: "extension_ui_request", id: "t", method: "input", title: "wrangle-tool",
                        placeholder: JSON.generate(["look"]))
    asks = <<~RUBY
      File.delete(File.join(dir, 'hold'))
      puts #{ask.inspect} if text.include?('wait')
      next if text.include?('wait')
    RUBY
    File.write(@fake, File.read(@fake).sub("next if text.include?('wait')") { asks })
    File.write(@fake, File.read(@fake).sub("when 'abort' then", <<~RUBY))
      when 'abort'
        File.write(__FILE__ + '.held', File.exist?(File.join(dir, 'hold')))
    RUBY
  end

  def assert_stopped(on_term)
    released = File.join(@dir, "released")
    slow_tool(on_term, released)
    Open3.popen3(@env, RbConfig.ruby, Wrangle::AgentCommand::EXE, "agent", "--session") do |input, output, err, _|
      Timeout.timeout(20) do
        input.puts(JSON.generate(type: "request", id: 7, text: "wait", app: "Notes"))
        sleep 0.05 until File.size?("#{released}.pid")
        input.puts(JSON.generate(type: "stop"))
        line = output.gets or flunk(err.read)
        assert_equal({ "type" => "failed", "request" => 7, "text" => "Stopped" }, JSON.parse(line))
        yield released
        assert_raises(Errno::ESRCH, Errno::EPERM) { Process.kill(0, Integer(File.read("#{released}.pid"))) }
      end
    end
    assert_equal "true", File.read("#{@fake}.held")
  end

  # For the app's trace: why an act step failed, without what else the screen says.
  def test_a_failed_step_says_why
    lines, = session({ type: "request", id: 4, text: "fail", app: "Notes" })
    problems = lines.select { _1["type"] == "problem" }.map { _1.values_at("request", "text") }
    assert_equal [[4, "step 1 click STOPPED: 2 places say that\nNothing was clicked."]], problems
  end

  def test_every_line_names_its_request
    replies, = session({ type: "request", id: 3, text: "hello", app: "Notes" },
                       { type: "request", id: 4, text: "hi there", app: "Safari" })
    assert_equal([["done", 3], ["failed", 4]], replies.map { |reply| reply.values_at("type", "request") })
    # One that arrives while another is at work fails under its own name.
    replies, = session({ type: "request", id: 5, text: "wait", app: "Notes" },
                       { type: "request", id: 6, text: "hello", app: "Notes" }, { type: "stop" })
    assert_equal([["failed", 6], ["failed", 5]], replies.map { |reply| reply.values_at("type", "request") })
  end

  # A stopped request is over once pi settles: the session's pi lives on for the next sentences.
  def test_a_stop_leaves_the_agent_running
    input, app = IO.pipe
    session = Wrangle::AgentSession.new(binary: @fake, settle: 5, front: -> { %w[Notes com.apple.Notes] }, input:)
    out, = capture_io do
      with_env(@env) do
        runner = Thread.new { session.run(["--session"]) }
        app.puts(%({"type":"request","text":"wait","app":"Notes"}))
        # The agent has the request once its program has been started.
        soon { File.exist?("#{@fake}.args") }
        sleep 0.5
        app.puts(%({"type":"stop"}))
        soon { $stdout.string.include?("Stopped") }
        app.puts(%({"type":"request","text":"hello","app":"Notes"}))
        soon { $stdout.string.include?("Did Spoken") }
        app.close
        assert_equal 0, runner.value
      end
    end
    assert_equal([{ "type" => "failed", "text" => "Stopped" },
                  { "type" => "done", "text" => "Did Spoken request: hello?" }],
                 out.lines.map { JSON.parse(_1) })
    assert_equal 1, File.readlines("#{@fake}.args").size
  end

  # As soon as it is so, however slow this computer is just now.
  def soon
    Timeout.timeout(15) { sleep 0.02 until yield }
  end

  def test_a_sentence_not_for_the_agent_is_silent
    replies, = session({ type: "request", text: "mumble", app: "Notes" })
    assert_equal [{ "type" => "done", "text" => "", "silent" => true }], replies
  end

  def test_the_front_app_is_pinned_for_every_request
    replies, = session({ type: "request", text: "click it", app: "Safari" },
                       { type: "request", text: "", app: "Notes" })
    assert_equal(["Safari is no longer in front; nothing was sent", "Nothing was said"], replies.map { _1["text"] })
    refute_path_exists "#{@fake}.seen"
  end

  def test_a_crashed_agent_fails_its_request_and_ends
    replies, status = session({ type: "request", text: "crash now", app: "Notes" })
    assert_equal [{ "type" => "failed", "text" => "The agent stopped" }], replies
    refute_predicate status, :success?
  end

  # Each request has its own time limit; a request over it ends the session's pi.
  def test_a_request_that_runs_too_long_ends_the_agent
    input, app = IO.pipe
    app.puts(%({"type":"request","text":"wait","app":"Notes"}))
    session = Wrangle::AgentSession.new(binary: @fake, limit: 0.3, front: -> { %w[Notes com.apple.Notes] }, input:)
    out, = capture_io do
      with_env(@env) { assert_equal 1, session.run(["--session"]) }
    end
    assert_equal([{ "type" => "failed", "text" => "Agent timed out after 0.3 seconds" }],
                 out.lines.map { JSON.parse(_1) })
  end

  def test_a_no_is_noted_and_done_carries_no_ran
    session = Wrangle::AgentSession.new(binary: @fake, front: nil)
    session.instance_variable_set(:@dir, @dir)
    run = Wrangle::AgentRun.new
    session.instance_variable_set(:@run, run)
    session.instance_variable_set(:@last_read, [%w[Notes com.apple.Notes], ""])
    run.record_ran("step" => { "action" => "click", "says" => "Save" }, "app" => "Notes", "bundle" => "com.apple.Notes",
                   "site" => "", "said" => true, "changed" => true)
    session.instance_variable_set(:@asked, { id: 1, pi: "p", digest: "d" })
    session.define_singleton_method(:to_pi) { |**| nil }
    session.send(:answered, 1, false)
    assert run.refused?
    fields = session.send(:done_fields, "x")
    refute fields.key?(:ran)
    refute fields.key?(:end)
  end

  def test_a_replay_stop_with_no_tool_finishes_without_a_wedged_timer
    session = Wrangle::AgentSession.new(binary: @fake, settle: 0.05, front: nil)
    session.instance_variable_set(:@dir, @dir)
    request = { id: 1 }
    session.instance_variable_set(:@request, request)
    session.instance_variable_set(:@replay, Object.new)
    session.define_singleton_method(:hold) { |_| nil }
    session.define_singleton_method(:tool_group) { nil }
    finished = false
    session.define_singleton_method(:finish) do
      finished = true
      instance_variable_set(:@request, nil)
    end
    session.send(:halt, "Stopped")
    assert finished
    assert_raises(Timeout::Error) { Timeout.timeout(0.2) { session.instance_variable_get(:@queue).pop } }
  end

  def test_a_replay_stop_while_a_tool_runs_sets_the_wedged_timer
    session = Wrangle::AgentSession.new(binary: @fake, settle: 0.05, front: nil)
    session.instance_variable_set(:@dir, @dir)
    request = { id: 1 }
    session.instance_variable_set(:@request, request)
    session.instance_variable_set(:@replay, Object.new)
    session.define_singleton_method(:hold) { |_| nil }
    session.define_singleton_method(:group) { |_, _| nil }
    session.define_singleton_method(:tool_group) { 999_999 }
    session.define_singleton_method(:finish) { nil }
    session.send(:halt, "Stopped")
    kind, value = Timeout.timeout(2) { session.instance_variable_get(:@queue).pop }
    assert_equal :wedged, kind
    assert_same request, value
  end

  def test_usage
    _, err, status = Open3.capture3(@env, RbConfig.ruby, Wrangle::AgentCommand::EXE, "agent", "--session", "x")
    assert_equal 2, status.exitstatus
    assert_includes err, "usage"
  end

  def with_env(env)
    saved = env.keys.to_h { [_1, ENV.fetch(_1, nil)] }
    env.each { |key, value| ENV[key] = value }
    yield
  ensure
    saved.each { |key, value| ENV[key] = value }
  end

  def direct_session(models: Wrangle::AgentModels.new({}), front: %w[Notes com.apple.Notes])
    session = Wrangle::AgentSession.new(front: -> { front })
    session.instance_variable_set(:@dir, @dir)
    session.instance_variable_set(:@models, models)
    session.instance_variable_set(:@request, { id: 1 })
    session.instance_variable_set(:@run, Wrangle::AgentRun.new(said: "read"))
    session.instance_variable_set(:@to_pi, StringIO.new)
    session
  end

  def direct_lines(session)
    session.instance_variable_get(:@to_pi).string.lines.map { JSON.parse(_1) }
  end

  def replies_until_done(*lines)
    Open3.popen3(@env, RbConfig.ruby, Wrangle::AgentCommand::EXE, "agent", "--session") do |input, output, _, child|
      Timeout.timeout(20) do
        lines.each { input.puts(JSON.generate(_1)) }
        input.flush
        replies = []
        loop do
          reply = JSON.parse(output.gets)
          replies << reply
          break if %w[done failed].include?(reply["type"])
        end
        input.close
        [replies, child.value]
      end
    end
  end

  def test_fallback_after_a_model_error_resends_the_prompt
    configure(model: "sample/fast")
    replies, = replies_until_done({ type: "request", text: "outage", app: "Notes" })
    assert_includes replies.find { _1["type"] == "step" }["text"], "Using pi’s default."
    assert_equal "failed", replies.last["type"]
    assert_equal 2, types.count("prompt")
    assert_equal ["Spoken request: outage"] * 2, seen.map(&:first)
  end

  def test_prompt_refusal_falls_back_once_for_the_usual_model
    configure(model: "sample/fast")
    replies, = replies_until_done({ type: "request", text: "refused", app: "Notes" })
    assert_includes replies.find { _1["type"] == "step" }["text"], "Using pi’s default."
    assert_equal "failed", replies.last["type"]
    assert_includes replies.last["text"], "provider refused"
    assert_equal 2, types.count("prompt")
  end

  def test_prompt_refusal_never_falls_back_for_a_rule_model
    configure(rules: [{ words: ["refused"], model: "sample/private" }])
    replies, = session({ type: "request", text: "refused", app: "Notes" })
    assert_equal "failed", replies.first["type"]
    assert_includes replies.first["text"], "Could not use agent model sample/private."
    refute(replies.any? { _1["type"] == "step" && _1["text"].to_s.include?("default") })
    assert_equal 1, types.count("prompt")
  end

  def test_prompt_waits_for_the_model_switch_to_be_acknowledged
    models = Wrangle::AgentModels.new("agent" => { "rules" => [{ "apps" => ["Writer"], "model" => "sample/private" }] })
    session = direct_session(models:, front: %w[Writer org.writer])
    session.send(:to_pi, { type: "prompt", message: "Spoken request: read" })
    lines = direct_lines(session)
    assert_equal 1, lines.size
    assert_equal({ "type" => "set_model", "id" => lines[0]["id"], "provider" => "sample", "modelId" => "private" },
                 lines[0])
    session.send(:to_pi, { type: "steer", message: "The user corrects you: wait" })
    assert_equal 1, direct_lines(session).size
    session.send(:model_response, { "success" => true, "data" => { "provider" => "sample", "id" => "private" } })
    sent = direct_lines(session)
    assert_equal(%w[set_model prompt steer], sent.map { _1["type"] })
    assert_equal(["Spoken request: read", "The user corrects you: wait"], sent.drop(1).map { _1["message"] })
  end

  def test_late_model_response_after_the_request_ended_changes_nothing
    models = Wrangle::AgentModels.new("agent" => { "rules" => [{ "apps" => ["Writer"], "model" => "sample/private" }] })
    session = direct_session(models:, front: %w[Writer org.writer])
    session.send(:to_pi, { type: "prompt", message: "Spoken request: read" })
    session.instance_variable_set(:@request, nil)
    session.send(:model_response, { "success" => true, "data" => { "provider" => "sample", "id" => "private" } })
    assert_equal(%w[set_model], direct_lines(session).map { _1["type"] })
  end

  def test_to_pi_after_the_request_ended_sends_nothing
    session = direct_session
    session.instance_variable_set(:@request, nil)
    assert_nil session.send(:to_pi, { type: "prompt", message: "Spoken request: read" })
    assert_empty session.instance_variable_get(:@to_pi).string
  end

  def test_an_opened_step_routes_the_speech_origin_not_the_page
    models = Wrangle::AgentModels.new("agent" => { "unknown_site" => "sample/unknown",
                                                   "rules" => [{ "sites" => ["example.com"],
                                                                 "model" => "sample/private" }] })
    session = direct_session(models:)
    entry = { "step" => { "action" => "open", "app" => "Safari" }, "app" => "Safari",
              "bundle" => "com.apple.Safari", "site" => "" }
    session.instance_variable_get(:@run).record_ran(entry)
    session.send(:to_pi, { type: "prompt", message: "Spoken request: read" })
    assert_equal([["prompt", "Spoken request: read"]], direct_lines(session).map { [_1["type"], _1["message"]] })
  end

  def test_tool_request_with_an_unknown_front_is_cancelled_and_fails
    models = Wrangle::AgentModels.new("agent" => { "rules" => [{ "apps" => ["Writer"], "model" => "sample/private" }] })
    session = direct_session(models:, front: ["", ""])
    error = assert_raises(Wrangle::AgentSources::UnknownFront) do
      session.send(:tool_request, { "id" => "t", "placeholder" => JSON.generate(["look"]) })
    end
    assert_includes error.message, "front app is unknown"
    assert_equal [{ "type" => "extension_ui_response", "id" => "t", "cancelled" => true }], direct_lines(session)
  end

  def test_tool_request_after_the_request_ended_is_cancelled_without_routing
    models = Wrangle::AgentModels.new("agent" => { "rules" => [{ "apps" => ["Writer"], "model" => "sample/private" }] })
    session = direct_session(models:, front: ["", ""])
    session.instance_variable_set(:@request, nil)
    session.send(:tool_request, { "id" => "t", "placeholder" => JSON.generate(["look"]) })
    assert_equal [{ "type" => "extension_ui_response", "id" => "t", "cancelled" => true }], direct_lines(session)
  end
end
