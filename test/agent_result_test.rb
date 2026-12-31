# frozen_string_literal: true

require "test_helper"
require "stringio"

class AgentResultTest < Minitest::Test
  class Session < Wrangle::AgentSession
    attr_reader :response, :run, :messages

    def prepare(text, dir, restricted: false, repaired: false)
      @dir = dir
      @protocol = true
      @models = Wrangle::AgentModels.new(restricted ? { "agent" => { "unknown_site" => "demo/safe" } } : {})
      fresh(%w[Writer demo.writer], text)
      @request = { id: 1 }
      @repaired = repaired
      pi_event("type" => "message_end", "message" => { "role" => "assistant", "stopReason" => "toolUse",
                                                       "content" => [{ "type" => "toolCall" }] })
      pi_event("type" => "tool_execution_start", "toolName" => "act", "args" => { "final" => true })
    end

    def emit(*) = nil

    def raw_send(message)
      (@messages ||= []) << message
      @response = JSON.parse(message[:value]) if message[:value]
    end

    def result(report, code: 0, run: @run, stdout: "private label")
      tool_done("tool", run, stdout, "private error", report, code)
      @response
    end
  end

  def setup
    super
    @dir = Dir.mktmpdir
    @session = Session.new(front: -> { %w[Writer demo.writer] })
  end

  def teardown
    FileUtils.remove_entry(@dir)
    super
  end

  def complete(text, *steps, repaired: false)
    @session.prepare(text, @dir, repaired:)
    report = steps.map { JSON.generate(observed_step: true, ran: { step: _1 }) }.join("\n")
    @session.result(report)["done"]
  end

  def test_type
    assert_equal "Typed the text.", complete("Type hello world", { action: "type", text: "hello world" })
    steps = [{ action: "type", text: "red" }, { action: "type", text: "blue" }]
    assert_equal "Typed the text, then typed the text.", complete("Type red then type blue", *steps)
  end

  def test_player
    assert_equal "Playback is on.", complete("play", { action: "play" })
    assert_equal "Playback is paused.", complete("pause", { action: "pause" })
  end

  def test_address
    %w[https://example.com/a http://127.0.0.1:18838/a].each do |url|
      assert_equal "The address is in the browser.", complete("open #{url}", { action: "open", url: })
    end
  end

  def test_open_and_click
    steps = [{ action: "open", app: "Writer" }, { action: "click", says: "Blue" }]
    assert_equal "Opened Writer, then clicked “Blue”.", complete("Open Writer then click Blue", *steps)
  end

  def test_repaired_task
    assert_nil complete("Open Writer", { action: "open", app: "Writer" }, repaired: true)
  end

  def test_pixel_changes_are_not_scroll_proof
    assert_nil complete("Scroll down", { action: "wheel", to: "down" })
  end

  def test_unexpected_completion_failure_returns_control_to_model
    def @session.complete_order(*) = raise("unexpected")
    assert_nil complete("Open Writer", { action: "open", app: "Writer" })
    assert_equal 0, @session.response["code"]
  end

  def source(app, bundle, site)
    photo = File.join(@dir, "screen.jpg")
    File.write(photo, "photo")
    File.write("#{photo}.sources", JSON.generate([[app, bundle, site]] * 3))
    @session.instance_variable_set(:@sources, "#{photo}.sources")
    photo
  end

  def test_unrestricted_pictures_need_no_address
    ["localhost", "file:///tmp/sample", "about:blank", "", nil].each do |site|
      @session.prepare("look", @dir)
      photo = site ? source("Safari", "com.apple.Safari", site) : source("Writer", "demo.writer", "")
      @session.result("")
      assert_path_exists photo, site.inspect
    end
  end

  def test_app_only_rules_do_not_require_a_page_address
    models = Wrangle::AgentModels.new("agent" => { "rules" => [{ "model" => "sample/private", "apps" => ["Mail"] }] })
    ["localhost", "file:///tmp/sample", "about:blank", ""].each do |site|
      @session.prepare("look", @dir)
      @session.instance_variable_set(:@models, models)
      photo = source("Safari", "com.apple.Safari", site)
      assert_equal "private label", @session.result("")["stdout"]
      assert_path_exists photo
    end
  end

  def test_late_result_does_not_disable_current_check
    @session.prepare("look", @dir, restricted: true)
    photo = source("Safari", "com.apple.Safari", "")
    @session.result("", run: Wrangle::AgentRun.new)
    @session.result("")
    refute_path_exists photo
  end

  def test_failed_click_stops_after_two_attempts
    @session.prepare("act", @dir)
    twice = -> { @session.send(:repeated_failure?, ["act", "click Blue"]) }
    refute twice.call
    refute_includes @session.result("", code: 7)["stdout"], "failed twice"
    refute twice.call
    assert_includes @session.result("", code: 7)["stdout"], "failed twice"
    assert twice.call
    refute @session.send(:repeated_failure?, ["act", "click the second Blue"])
    # Another step that worked may have brought it to the screen.
    refute @session.send(:repeated_failure?, ["act", "scroll down"])
    refute_includes @session.result("", code: 0)["stdout"], "failed twice"
    refute twice.call
    @session.prepare("act", @dir)
    refute twice.call
  end

  def test_unverified_failure_drops_picture_and_diagnostics
    @session.prepare("act", @dir, restricted: true)
    photo = source("Safari", "com.apple.Safari", "")
    refute_includes @session.result("", code: 5).to_s, "private"
    refute_path_exists photo
  end

  def test_verified_failure_keeps_picture_and_diagnostics
    [5, 7].each do |code|
      @session.prepare("act", @dir, restricted: true)
      photo = source("Writer", "demo.writer", "")
      result = @session.result("", code:)
      assert_equal "private label", result["stdout"]
      assert_equal "private error", result["stderr"]
      assert_path_exists photo
    end
  end

  def test_failure_reasons_without_unbound_labels
    { 1 => "Step failed", 2 => "Blocked", 4 => "Waiting for permission", 5 => "Could not confirm",
      6 => "Paused", 7 => "Nothing was clicked" }.each do |code, reason|
      @session.prepare("act", @dir, restricted: true)
      photo = source("Writer", "demo.writer", "")
      report = JSON.generate(ran: { app: "Writer", bundle: "demo.writer", step: { action: "click", says: "Blue" } })
      value = @session.result(report, code:)
      refute_path_exists photo
      assert_includes value["stdout"], reason
      assert_includes value["stdout"], "Already done"
      refute_includes value.to_s, "private"
    end
  end

  def raw_source(content, photo: true)
    path = File.join(@dir, "screen.jpg")
    File.write(path, "photo") if photo
    File.write("#{path}.sources", content, perm: 0o600)
    @session.instance_variable_set(:@sources, "#{path}.sources")
    path
  end

  def test_unreadable_or_mismatched_sources_are_withheld
    cases = {
      "not json" => "not json\n",
      "a group of the wrong size" => "#{JSON.generate([["Writer", "demo.writer", ""]])}\n",
      "a source that is not three strings" => "#{JSON.generate([["Writer", 1, ""]] * 3)}\n",
      "a source without an app" => "#{JSON.generate([["", "demo.writer", ""]] * 3)}\n",
      "a source without a bundle" => "#{JSON.generate([["Writer", "", ""]] * 3)}\n"
    }
    cases.each do |name, content|
      @session.prepare("act", @dir, restricted: true)
      photo = raw_source(content)
      value = @session.result("private label", code: 0)
      assert_includes value["stdout"], "No picture available", name
      refute_includes value.to_s, "private label", name
      refute_path_exists photo, name
    end
  end

  def test_a_picture_with_no_sources_or_more_shots_than_sources_is_withheld
    @session.prepare("act", @dir, restricted: true)
    photo = raw_source("")
    assert_includes @session.result("", code: 0)["stdout"], "No picture available"
    refute_path_exists photo
    @session.prepare("act", @dir, restricted: true)
    raw_source(JSON.generate([["Writer", "demo.writer", ""]] * 3))
    value = @session.result("", code: 0, stdout: "shot 1\nshot 2\nshot 3\nshot 4\n")
    assert_includes value["stdout"], "No picture available"
  end

  def test_failed_step_with_nil_exit_status_needs_its_capture
    @session.prepare("act", @dir, restricted: true)
    raw_source(JSON.generate([["Writer", "demo.writer", ""]] * 3))
    report = JSON.generate(ran: { app: "Writer", bundle: "demo.writer", step: { action: "click", says: "Blue" } })
    value = @session.result(report, code: nil)
    assert_includes value["stdout"], "No picture available"
    assert_includes value["stdout"], "Already done"
  end

  def test_withheld_result_skips_unreadable_report_lines
    @session.prepare("act", @dir, restricted: true)
    raw_source(JSON.generate([["Writer", "demo.writer", ""]] * 3))
    ran = { app: "Writer", bundle: "demo.writer", site: "", step: { action: "click", says: "Blue" } }
    report = "not json\n#{JSON.generate(ran:)}\n"
    value = @session.result(report, code: 5)
    assert_includes value["stdout"], "Could not confirm"
    assert_includes value["stdout"], "Already done, do not do again: the first 1 steps"
  end

  def test_a_result_from_an_old_tool_is_cancelled_but_keeps_the_new_capture
    @session.prepare("act", @dir, restricted: true)
    photo = raw_source(JSON.generate([["Writer", "demo.writer", ""]] * 3))
    @session.instance_variable_set(:@source_owner, StringIO.new)
    @session.instance_variable_set(:@to_pi, to_pi = StringIO.new)
    @session.send(:tool_done, "tool", @session.run, "private", "", "", 0, StringIO.new)
    assert_equal({ "type" => "extension_ui_response", "id" => "tool", "cancelled" => true },
                 JSON.parse(to_pi.string.lines.last))
    assert_path_exists photo
  end

  def test_repeated_failure_is_refused_before_another_tool_starts
    @session.prepare("act", @dir)
    twice = -> { @session.send(:repeated_failure?, ["act", "click Blue"]) }
    twice.call
    @session.result("", code: 7)
    twice.call
    @session.result("", code: 7)
    @session.send(:tool_request, { "id" => "t", "placeholder" => JSON.generate(["act", "click Blue"]) })
    assert_equal 2, @session.response["code"]
    assert_includes @session.response["stdout"], "failed twice"
  end

  def test_tool_request_reports_a_sealed_change
    @session.prepare("look", @dir)
    @session.define_singleton_method(:start_tool) do |_args|
      raise Wrangle::DriverError, "Wrangle Voice changed since it started; run `wrangle voice` again."
    end
    @session.send(:tool_request, { "id" => "t", "placeholder" => JSON.generate(["look"]) })
    assert_equal 1, @session.response["code"]
    assert_includes @session.response["stderr"], "changed since it started"
  end

  def test_failed_step_without_exit_status_still_counts_for_repeat
    @session.prepare("act", @dir)
    twice = -> { @session.send(:repeated_failure?, ["act", "click Blue"]) }
    refute twice.call
    @session.result("", code: nil)
    twice.call
    assert_includes @session.result("", code: nil)["stdout"], "failed twice"
  end

  def test_withheld_result_replaces_a_pending_question_with_a_plain_allow
    @session.prepare("act", @dir, restricted: true)
    raw_source("not json\n")
    @session.run.ask(from: 0, question: "Delete the note?", detail: "Notes", done: "done")
    value = @session.result("", code: 5)
    assert_equal({ "from" => 0, "question" => "Allow?", "detail" => "the proposed step", "done" => "" },
                 value["pending"])
    assert_includes value["stdout"], "No picture available"
  end

  def test_click_feedback_emits_a_proven_click
    @session.prepare("click Blue", @dir)
    emitted = []
    @session.define_singleton_method(:emit) { |type, **fields| emitted << [type, fields] }
    report = "#{JSON.generate(observed_step: true)}\n" \
             "#{JSON.generate(ran: { step: { action: "click", says: "Blue" }, changed: true })}\n"
    @session.result(report, code: nil)
    assert_empty emitted
    @session.result(report, code: 0)
    assert_includes emitted, ["step", { text: "Clicked “Blue”" }]
  end
end
