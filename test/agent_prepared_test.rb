# frozen_string_literal: true

require "test_helper"
require "stringio"
require "timeout"

class AgentPreparedTest < Minitest::Test
  def setup
    super
    @input, @writer = IO.pipe
    @reports, @report = IO.pipe
    @run = Wrangle::AgentRun.new(input: @input, report: @report, asks: true)
  end

  def teardown
    [@input, @writer, @reports, @report].each(&:close)
    super
  end

  def test_only_the_matching_digest_is_accepted
    @writer.puts "yes abc"
    assert @run.confirm_click?(digest: "abc")
    assert_equal({ "prepared" => { "digest" => "abc" } }, JSON.parse(@reports.gets))
    @writer.puts "yes abc"
    refute @run.confirm_click?(digest: "def")
  end

  def test_explicit_yes_holds_only_after_the_approved_click
    @writer.puts "yes-and-hold abc"
    assert @run.confirm_click?(digest: "abc")
    refute @run.interrupted?
    @writer.puts "resume"
    refute @run.interrupted?
    refute @run.held?
    @writer.puts "yes-and-hold def"
    assert @run.confirm_click?(digest: "def")
    @writer.puts "corrected"
    assert @run.interrupted?
    assert @run.held?
  end

  def test_hold_and_eof_cancel
    @writer.puts "hold", "yes abc"
    refute @run.confirm_click?(digest: "abc")
    @writer.close
    refute @run.confirm_click?(digest: "def")
  end

  class FakeClick < Wrangle::AgentTool
    attr_accessor :change

    def prepared_command(guard, checked)
      script = <<~'RUBY'
        abort unless ARGV.include?("--prepare-click") && !ARGV.include?("--allow-ask")
        report = IO.for_fd(4, "w")
        report.sync = true
        if ARGV.include?("--ordinary")
          warn "Ask: a control asks"
          exit 4
        end
        report.puts '["one-use",["a control asks"]]'
        exit 1 unless STDIN.gets == "go one-use\n"
        if ARGV.include?("--interrupted")
          report.puts "not pressed"
          exit 5
        end
        report.close
        if ARGV.include?("--changed")
          warn "what is under the pointer changed; nothing was clicked"
          exit 5
        end
        warn "Observed click effect"
        puts "step 1 ok"
      RUBY
      flags = change ? ["--#{change}"] : []
      self.change = false
      [RbConfig.ruby, "-e", script, "--", *flags, *preparation_args(guard, checked)]
    end
  end

  def fake_click(answer)
    front = %w[Mail com.apple.mail]
    @run.pin(*front)
    guard = -> { Wrangle::AgentGuard.new(front:, run: @run, spoken: "click Send", asks: true) }
    check = lambda do |args|
      flunk "duplicate check" if answer == :ordinary
      assert_includes args, "--check-only"
      ["", "Ask: a control asks\n", Struct.new(:exitstatus, :success?).new(4, false)]
    end
    tool = FakeClick.new(run: @run, guard:, shot: "unused", mac: check)
    tool.change = { stale: :changed, interrupted: :interrupted, ordinary: :ordinary }[answer]
    reply = Thread.new { reply_to_click(answer) } unless answer == :ordinary
    code = nil
    capture_io { Timeout.timeout(5) { code = tool.run('click "Send"') } }
    return code if answer == :ordinary

    assert_includes reply.value["reasons"], "a control asks"
    assert_nil @run.pending unless %i[stale held].include?(answer)
    code
  ensure
    reply&.kill
  end

  def reply_to_click(answer)
    loop do
      question = JSON.parse(@reports.gets)["prepared"] or next
      digest = question.fetch("digest")
      if answer == :held
        @writer.puts "hold", "resume", "yes #{digest}"
      else
        @writer.puts(answer.is_a?(Symbol) ? "yes #{digest}" : answer)
      end
      break question
    end
  end

  def test_no_second_check_when_helper_finished_check_only
    assert_equal 4, fake_click(:ordinary)
    assert_includes @run.pending["reasons"], "a control asks"
  end

  def test_held_answer_gets_a_fresh_question_after_resume
    assert_equal 4, fake_click(:held)
    assert @run.pending
    assert_empty @run.ran
  end

  def test_changed_control_requires_a_fresh_answer
    assert_equal 4, fake_click(:stale)
    assert @run.pending
    assert_empty @run.ran
  end

  def test_child_only_runs_once_for_the_current_digest
    assert_equal 0, fake_click(:yes)
    assert_equal 1, @run.ran.size
  end

  def test_interrupted_before_press_does_not_poison_future_steps
    assert_equal 5, fake_click(:interrupted)
    refute @run.playback_pending
  end

  def test_wrong_digest_never_reaches_the_child
    assert_equal 2, fake_click("yes stale")
    assert_empty @run.ran
  end

  def broker(wait: 30)
    session = Wrangle::AgentCommand.new(wait:)
    session.instance_variable_set(:@run, @run)
    session.instance_variable_set(:@tell_tool, @writer)
    session.instance_variable_set(:@asks, true)
    session.instance_variable_set(:@protocol, true)
    session
  end

  def ask(session, digest)
    question = { "question" => "Send?", "detail" => "Mail", "digest" => digest }
    out, = capture_io { session.send(:prepared_question, @run, @writer, question) }
    refute_includes out, digest
    JSON.parse(out).fetch("id")
  end

  def test_private_question_is_seen_before_the_child_exits_and_not_forwarded
    session = broker
    script = <<~'RUBY'
      report = IO.for_fd(3, "w")
      report.puts '{"prepared":{"digest":"private"}}'
      report.flush
      abort unless STDIN.gets == "yes private\n"
      report.puts '{"observed_step":true}'
    RUBY
    Open3.popen3(RbConfig.ruby, "-e", script, 3 => @report) do |input, output, errors, child|
      @report.close
      result = Timeout.timeout(5) do
        session.send(:finished, [output, errors, @reports], child) do |question|
          input.puts "yes #{question.fetch("digest")}"
        end
      end
      assert_equal ["", "", "{\"observed_step\":true}\n", 0], result
    end
  end

  def test_late_or_repeated_answers_do_not_release_a_second_question
    session = broker
    first = ask(session, "first-digest")
    session.send(:answered, first, true)
    assert_equal "yes first-digest\n", @input.gets
    second = ask(session, "second-digest")
    session.send(:answered, first, true)
    refute @input.wait_readable(0)
    session.send(:answered, second, false)
    assert_equal "no\n", @input.gets
  end

  def test_explicit_answer_does_not_retire_the_prepared_id_with_a_hold
    session = broker
    Dir.mktmpdir do |dir|
      session.instance_variable_set(:@dir, dir)
      id = ask(session, "step")
      session.send(:app_event, "type" => "answer", "id" => id, "yes" => true, "holdAfter" => true)
      assert_equal "yes-and-hold step\n", @input.gets
      assert_path_exists File.join(dir, "hold")
      refute @input.wait_readable(0)
    end
  end

  def test_deadline_checked_even_before_the_timeout_event_is_processed
    session = broker(wait: 0)
    session.send(:answered, ask(session, "expired-digest"), true)
    assert_equal "no\n", @input.gets
  end

  def test_early_feedback_requires_proof_of_this_click
    session = Wrangle::AgentSession.new
    step = { "action" => "click", "says" => "Send" }
    report = JSON.generate(ran: { step:, changed: true })
    assert_nil session.send(:click_feedback, report)
    proof = "{\"observed_step\":true}\n"
    assert_equal "Clicked “Send”", session.send(:click_feedback, proof + report)
    assert_nil session.send(:click_feedback, proof + report.sub("true", "false"))
    assert_nil session.send(:click_feedback, "#{proof}{}\n#{report}")
  end

  def test_prepared_question_for_another_run_or_tool_is_ignored
    session = broker
    question = { "question" => "Send?", "detail" => "Mail", "digest" => "d" }
    out, = capture_io { session.send(:prepared_question, Wrangle::AgentRun.new, @writer, question) }
    assert_empty out
    refute @input.wait_readable(0)
    out, = capture_io { session.send(:prepared_question, @run, StringIO.new, question) }
    assert_empty out
    refute @input.wait_readable(0)
  end

  def test_prepared_question_while_held_is_declined
    session = broker
    session.instance_variable_set(:@held, true)
    question = { "question" => "Send?", "detail" => "Mail", "digest" => "d" }
    out, = capture_io { session.send(:prepared_question, @run, @writer, question) }
    assert_empty out
    assert_equal "no\n", @input.gets
  end

  def test_hold_retires_a_prepared_question_and_its_late_yes
    session = broker
    Dir.mktmpdir do |dir|
      session.instance_variable_set(:@dir, dir)
      id = ask(session, "step")
      session.send(:app_event, "type" => "hold")
      assert_equal "hold\n", @input.gets
      assert_path_exists File.join(dir, "hold")
      session.send(:answered, id, true)
      refute @input.wait_readable(0)
    end
  end

  def test_stale_prepared_answer_after_the_tool_was_replaced_is_ignored
    session = broker
    id = ask(session, "step")
    session.instance_variable_set(:@tell_tool, nil)
    session.send(:answered, id, true)
    refute @input.wait_readable(0)
    refute @run.refused?
  end

  def test_tool_end_retires_the_pending_prepared_question
    session = broker
    id = ask(session, "step")
    session.send(:tool_done, "t", @run, "", "", "", 0, @writer)
    session.send(:answered, id, true)
    assert_nil @input.gets
  end

  def test_click_feedback_requires_a_plain_click_with_a_string_label
    session = Wrangle::AgentSession.new
    proof = "{\"observed_step\":true}\n"
    [nil, { action: "open", says: "Blue" }, { action: "click", says: "Blue", number: 2 },
     { action: "click", says: 123 }, { action: "click" }].each do |step|
      report = JSON.generate(ran: { step:, changed: true })
      assert_nil session.send(:click_feedback, proof + report), step.inspect
    end
    report = JSON.generate(ran: { step: { action: "click", says: "Blue" }, changed: true })
    assert_equal "Clicked “Blue”", session.send(:click_feedback, proof + report)
  end
end
