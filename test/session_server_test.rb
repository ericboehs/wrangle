# frozen_string_literal: true

require "test_helper"
require "zlib"
require_relative "fixtures/fake_cdp"
require_relative "fixtures/scripted_jev"

# The interactive layer exists so an agent can notice it was wrong and course-correct. These tests
# are about that: does a reply say what changed, and does a refusal say what to do about itself.
class SessionServerTest < Minitest::Test
  parallelize_me!
  include BridgeHelpers

  def setup
    super
    @socket = File.join(@tmpdir, "test.sock")
  end

  def teardown
    stop_server
    super
  end

  def timing = { timing: @clock }

  def serving(session: nil, **config)
    session ||= dedicated(**config)
    server = Wrangle::SessionServer.new(@socket, {}, session:, **timing)
    @thread = Thread.new { server.run }
    @thread.abort_on_exception = false
    client = Wrangle::SessionClient.new(@socket)
    sleep 0.02 until File.socket?(@socket)
    client
  end

  def test_scroll_amount_reaches_the_page_for_act_and_steps
    client = serving
    client.call("observe")
    client.call("act", ref: 4, amount: 0.25, settle: 0)
    client.call("steps", steps: [{ ref: 4, amount: 3 }], settle: 0)
    assert_equal([0.25, 3], page_ops.select { _1["op"] == "act" }.map { _1["amount"] })
  end

  def test_steps_report_each_act_and_count_deliveries
    client = serving
    client.call("observe")
    list = [{ ref: 1, text: "Lisbon" }, { ref: 1, select_range: "1:4" }, { ref: 4 }]
    value = client.call("steps", steps: list, settle: 0).fetch("value")
    assert_equal 3, value["completed"]
    assert_equal(%w[fill select_range scroll], value["steps"].map { _1["kind"] })
    assert_equal "1:4", value["steps"][1]["select_range"]
    assert(value["steps"].all? { _1["ok"] })
    assert_equal 3, client.call("status")["value"]["actions_taken"]
  end

  def test_steps_choose_one_of_several_options_of_the_same_menu
    options = %w[Blue Green].map.with_index do |name, i|
      { "id" => "s#{i}", "kind" => "select", "node" => 1, "role" => "combobox", "label" => "Colour → #{name}",
        "value" => name, "current_value" => "Red" }
    end
    client = serving(extra_actions: options)
    observed = client.call("observe").fetch("value")
    ref = observed["actions"].find { _1["label"] == "Colour → Green" }.fetch("ref")

    value = client.call("steps", steps: [{ ref: 1, text: "Rose" }, { ref: }], settle: 0).fetch("value")

    assert_equal 2, value["completed"], value["stopped"]
    assert_equal "Green", page_ops.reverse.find { _1["op"] == "act" }.dig("action", "value")
  end

  def test_upload_result_is_reported_in_the_act_reply
    path = File.join(@tmpdir, "clip.mp4")
    File.binwrite(path, "data")
    upload = { "id" => "u1", "kind" => "upload", "node" => 1, "role" => "file",
               "label" => "Upload clip", "accept" => "video/*" }
    client = serving(extra_actions: [upload])
    observed = client.call("observe").fetch("value")
    ref = observed["actions"].find { |action| action["kind"] == "upload" }.fetch("ref")

    value = client.call("act", ref:, files: [path], settle: 0).fetch("value")

    assert_equal "clip.mp4", value.dig("upload", "files", 0, "name")
    assert_equal 4, value.dig("upload", "files", 0, "size")
    assert value.dig("upload", "accepted")
  end

  def test_steps_can_upload_a_file
    path = File.join(@tmpdir, "clip.mp4")
    File.binwrite(path, "data")
    upload = { "id" => "u1", "kind" => "upload", "node" => 1, "role" => "file",
               "label" => "Upload clip", "accept" => "video/*" }
    client = serving(extra_actions: [upload])
    observed = client.call("observe").fetch("value")
    ref = observed["actions"].find { |action| action["kind"] == "upload" }.fetch("ref")

    value = client.call("steps", steps: [{ ref:, file: path }], settle: 0).fetch("value")

    assert_equal 1, value["completed"]
    assert_equal "clip.mp4", value.dig("steps", 0, "upload", "files", 0, "name")
  end

  def test_steps_validate_every_ref_before_delivery
    client = serving
    client.call("observe")
    [[], [{ ref: 1 }] * 33, [{ ref: 1, text: "Lisbon" }, { ref: 99 }]].each do |list|
      reply = client.call("steps", steps: list)
      assert_equal "ArgumentError", reply["class"]
    end
    refute(page_ops.any? { _1["op"] == "act" })
  end

  def scripted_client(*errors, &change)
    session = dedicated
    page = session.observe
    session.define_singleton_method(:screenshot) { |path| ShotSession.new(page).screenshot(path) }
    calls = @deliveries = []
    session.define_singleton_method(:observe) { calls.empty? || !change ? page : change.call(page) }
    session.define_singleton_method(:act) do |action, _page, **|
      calls << action["node"]
      error = errors.shift
      raise error if error
    end
    client = serving(session:)
    client.call("observe")
    client
  end

  def test_steps_follow_nodes_after_a_control_appears
    client = scripted_client do |page|
      extra = page["actions"][2].merge("node" => 99)
      page.merge("actions" => [extra, *page["actions"]])
    end
    client.call("steps", steps: [{ ref: 1 }, { ref: 3 }], settle: 0)
    assert_equal [1, 2], @deliveries
  end

  def test_steps_stop_on_missing_or_ambiguous_controls
    [0, 2].each do |copies|
      client = scripted_client { |page| page.merge("actions" => page["actions"] * copies) }
      value = client.call("steps", steps: [{ ref: 1 }, { ref: 3 }, { ref: 2 }])["value"]
      reason = copies.zero? ? "is no longer on the page" : "matches multiple actions"
      assert_equal "step 2: Find stays #{reason}", value["stopped"]
      assert_equal 1, value["completed"]
      assert_equal [1], @deliveries
      stop_server
      FileUtils.rm_f(@socket)
    end
  end

  def replaced = Wrangle::StalePage.new("The document was replaced. Observe again.")

  def test_steps_retry_replacement_but_stop_at_another_stale_error
    client = scripted_client(replaced, nil, Wrangle::StalePage.new("Moved"))
    value = client.call("steps", steps: [{ ref: 1 }, { ref: 3 }, { ref: 2 }])["value"]
    assert_equal [1, 1, 2], @deliveries
    assert value["steps"].first["retried"]
    assert_equal "step 2: Moved", value["stopped"]
    assert_equal 1, value["completed"]
    refute value["steps"].last["ok"]
  end

  def test_act_retries_document_replacement_once
    client = scripted_client(replaced)
    assert client.call("act", ref: 3, settle: 0)["value"]["retried"]
    assert_equal [2, 2], @deliveries
  end

  def test_act_preserves_the_first_stale_error_on_a_second_replacement
    client = scripted_client(replaced, Wrangle::StalePage.new("Document was replaced again"))
    assert_equal replaced.message, client.call("act", ref: 3)["error"]
    assert_equal [2, 2], @deliveries
  end

  def test_act_does_not_retry_a_missing_node
    client = scripted_client(replaced) { |page| page.merge("actions" => []) }
    assert_equal replaced.message, client.call("act", ref: 3)["error"]
    assert_equal [2], @deliveries
  end

  def test_cli_reports_a_stopped_safari_batch
    needs_swift
    client = scripted_client(nil, ArgumentError.new("Moved"))
    exe = File.expand_path("../exe/wrangle", __dir__)
    batch = '[{"ref":1,"shot":"window"},{"ref":3,"shot":true}]'
    args = [RbConfig.ruby, "-Ilib", exe, "steps", "--session", "test", "--batch", batch]
    output = IO.popen([{ "WRANGLE_HOME" => @tmpdir }, *args], &:read)
    path = output.match(/^shot    (.+)$/)[1]
    assert_equal [400, 340], Wrangle::Annotator.png_size(path)
    assert_includes output, 'step 1 fill "Destination" ok'
    assert_includes output, "1 completed; stopped at step 2: Moved"
    assert client.call("status")["ok"]
  end

  def stop_server
    thread = @thread
    @thread = nil
    thread&.kill
    thread&.join(1)
  end

  # The seam the run loop drives, without the socket in the way. `decide` watches the page while Jev
  # thinks and keeps the read; `observe!` may promote it, but only while it still describes the page.
  def seam(turns, thinks_for: 0.2, think_sleeper: @clock.method(:sleep), **config)
    Wrangle::SessionServer.new(
      @socket, {}, session: dedicated(**config),
                   jev: ScriptedJev.new(turns, thinks_for:, sleeper: think_sleeper), **timing
    )
  end

  def reads = page_ops.count { _1["op"] == "observe" }

  # Two looks: the one `decide` takes of the page it asks about, then the watcher's own.
  def answers_after_the_watcher_looks(turns)
    looks = LookCounter.new(dedicated)
    Wrangle::SessionServer.new(
      @socket, {}, session: looks,
                   jev: ScriptedJev.new(turns, thinks_for: 0.2, sleeper: looks.until_looked(2)), **timing
    )
  end

  def test_a_rejected_decision_reuses_the_read_taken_while_jev_was_thinking
    server = answers_after_the_watcher_looks([{ operation: "CLICK", target: "Find stays", confidence: 0.9 }])
    server.decide({ "goal" => "Press it" })
    taken = reads
    server.observe!

    assert_equal taken, reads
  end

  # The one way the watch could report the wrong thing: a read from before an action outliving the
  # page it was taken from. It is stamped with the action count, so after a mutation it is dropped.
  def test_a_read_taken_before_an_action_is_never_promoted_after_it
    server = answers_after_the_watcher_looks([{ operation: "CLICK", target: "Find stays", confidence: 0.9 }])
    step = server.decide({ "goal" => "Press it" })
    server.perform(step.fetch("choice"), nil)
    taken = reads
    server.observe!

    assert_equal taken + 1, reads
    assert_match(/1 places/, server.page["text"])
  end

  def test_place_moves_the_session_window_and_reports_where_it_went
    client = serving

    assert_equal [0, 25, 720, 975], client.call("place", bounds: [0, 25, 720, 975]).dig("value", "bounds")
    refused = client.call("place", bounds: "left")

    refute refused["ok"]
    assert_match(/bounds must be/, refused["error"])
  end

  def test_status_describes_the_window_without_observing_it
    value = serving.call("status").fetch("value")
    assert_equal "dedicated", value["mode"]
    assert value["owned"]
    assert_equal 0, value["actions_taken"]
    refute value["observed"]
  end

  def test_the_first_observation_numbers_every_action_and_has_nothing_to_compare
    value = serving.call("observe").fetch("value")
    assert_equal BridgeHelpers::FIXTURE_URL, value["url"]
    assert_nil value["changed"]
    assert_equal([1, 2, 3, 4, 5], value["actions"].map { |a| a["ref"] })
    assert_equal "Destination", value["actions"].first["label"]
    assert_equal 12, value["fingerprint"].length
  end

  def test_an_action_reports_what_moved_on_the_page
    client = serving
    client.call("observe")
    value = client.call("act", ref: 1, text: "Lisbon", settle: 0).fetch("value")

    assert_equal "Destination", value["executed"]
    assert_equal "fill", value["kind"]
    refute value["changed"]["same_page"]
    assert_operator value["changed"]["text_delta"], :>, 0
    assert_equal 1, client.call("status").dig("value", "actions_taken")
  end

  def test_a_page_that_only_changed_its_title_says_so
    report = Object.new.extend(Wrangle::SessionReport)
    page = { "actions" => [], "fingerprint" => "f", "url" => "u", "text" => "", "scroll" => { "y" => 0 } }
    changed = report.send(:change, page.merge("title" => "a"), page.merge("title" => "b"))

    assert changed["same_page"]
    assert changed["title_changed"]
    refute report.send(:change, page, page)["title_changed"]
  end

  def test_selection_uses_a_fill_ref_and_reports_the_range
    client = serving
    client.call("observe")
    client.call("act", ref: 1, text: "Lisbon", settle: 0)
    value = client.call("act", ref: 1, select_range: "1:4", settle: 0).fetch("value")
    assert_equal "select_range", value["kind"]
    assert_equal "1:4", value["selected_range"]
    assert_equal "isb", value["selected_text"]
    assert_equal 3, value["selected_length"]
  end

  def test_password_selection_reports_only_length
    client = serving(password: true)
    client.call("observe")
    client.call("act", ref: 1, text: "Lisbon", settle: 0)
    value = client.call("act", ref: 1, select_range: "1:4", settle: 0).fetch("value")
    assert_equal 3, value["selected_length"]
    refute value.key?("selected_text")
  end

  def test_invalid_selection_never_dispatches
    client = serving
    client.call("observe")
    ["", "-1:2", "1:1", "2:1", "0:2x"].each do |range|
      refute client.call("act", ref: 1, select_range: range)["ok"]
    end
    refute client.call("act", ref: 1, select_range: "0:1", text: "x")["ok"]
    refute client.call("act", ref: 2, select_range: "0:1")["ok"]
    assert_equal 0, client.call("status").dig("value", "actions_taken")
  end

  def test_an_unchanged_page_reports_that_nothing_moved
    client = serving
    client.call("observe")
    before = client.call("observe").fetch("value")
    after = client.call("observe").fetch("value")

    assert_equal before["fingerprint"], after["fingerprint"]
    assert after["changed"]["same_page"], "an unchanged page must report same_page"
    assert_empty after["changed"]["appeared"]
    assert_equal 0, after["changed"]["text_delta"]
  end

  # A click that navigates changes nothing for the first few hundred milliseconds. Settling must not
  # mistake that lag for a finished page, or it reports a working action as "nothing changed".
  def test_settling_watches_a_still_page_past_the_quiet_floor
    client = serving
    client.call("observe")
    elapsed = timed { client.call("observe", settle: 3) }

    assert_operator elapsed, :>=, Wrangle::SessionServer::QUIET_FLOOR - 0.2
    assert_operator elapsed, :<, 3.5, "it must still stop at the timeout"
  end

  def test_no_settle_returns_immediately
    client = serving
    client.call("observe")
    assert_operator timed { client.call("observe", settle: 0) }, :<, 0.5
  end

  def timed
    started = @clock.now
    yield
    @clock.now - started
  end

  def test_scrolling_reports_how_far_the_page_moved
    client = serving
    first = client.call("observe").fetch("value")
    scroll = first["actions"].find { |a| a["kind"] == "scroll" }
    value = client.call("act", ref: scroll["ref"], settle: 0).fetch("value")

    assert_equal 400, value["changed"]["scroll_delta"]
    assert_equal 400, value["scroll"]["y"]
    assert_equal 2400, value["scroll"]["height"]
  end

  def test_a_stale_reference_is_refused_with_a_recoverable_hint
    client = serving
    client.call("observe")
    reply = client.call("act", ref: 99)

    refute reply["ok"]
    assert_equal "ArgumentError", reply["class"]
    assert_match(/offered 5/, reply["error"])
    refute reply["terminal"]
    assert reply["retryable"]
    assert_match(/observe/i, reply["hint"])
  end

  def test_acting_before_observing_is_refused
    reply = serving.call("act", ref: 1)
    assert_equal "ArgumentError", reply["class"]
    assert_match(/Observe before acting/, reply["error"])
  end

  def test_a_lost_scope_is_reported_as_terminal
    client = serving(grow_tabs_after: 2)
    client.call("observe")
    reply = client.call("observe")

    refute reply["ok"]
    assert_equal "ScopeLost", reply["class"]
    assert reply["terminal"], "a lost scope ends the session"
    refute reply["retryable"]
    assert_match(/cannot continue/i, reply["hint"])
  end

  def test_an_unconfirmed_action_is_terminal_and_never_repeated
    client = serving(act: "unconfirmed")
    client.call("observe")
    reply = client.call("act", ref: 1, text: "Lisbon", settle: 0)

    assert_equal "DeliveryUnknown", reply["class"]
    assert reply["terminal"]
    assert_equal(1, page_ops.count { |op| op["op"] == "act" })
  end

  # Text read off a cached observation reports the page as it was before the last navigation
  # finished, so it is always read fresh — and a settle applies to it the same way it does to a look.
  def test_text_can_be_settled_for_like_an_observation
    client = serving
    client.call("observe")

    assert_includes client.call("text", settle: 1).dig("value", "text"), "slow down"
  end

  # --- settling on a page that is actually moving ------------------------------------------------

  # The quiet floor exists because two identical reads can arrive before the browser has begun. A
  # page that genuinely moves and then stops should be waited out and then reported as having moved.
  def test_a_page_that_moves_and_then_stops_is_waited_out_and_reported_as_changed
    client = serving(drifts: 3)
    client.call("observe")

    value = client.call("observe", settle: 5).fetch("value")

    assert value["changed"], "the page moved, so the reply should say so"
  end

  # Waiting for quiet is a proxy. Waiting for the thing you need is the real test, and a results list
  # may never go quiet at all — so being told what to look for ends the wait as soon as it appears.
  def test_being_told_what_to_look_for_stops_the_wait_as_soon_as_it_appears
    client = serving(drifts: 40)
    client.call("observe")

    elapsed = timed { client.call("act", ref: 1, text: "Lisbon", settle: 10, expect: "Lisbon") }

    assert_operator elapsed, :<, Wrangle::SessionServer::QUIET_FLOOR,
                    "it should not sit out the quiet floor once the text is on the page"
  end

  # The opposite case: told to wait for something that never comes, it waits out its timeout rather
  # than returning the moment the page happens to hold still.
  def test_waiting_for_something_that_never_arrives_waits_out_the_timeout
    client = serving(drifts: 500) # Enough that the page is still moving when the deadline arrives.
    client.call("observe")

    elapsed = timed { client.call("act", ref: 1, text: "Lisbon", settle: 2, expect: "never appears") }

    assert_operator elapsed, :>=, 2
  end

  # --- a run with nothing in it ------------------------------------------------------------------

  # A run with no budget does no work and stops at nothing. Every summary field that describes "the
  # last step" has to cope with there being no last step, and a run refusing to start is the ordinary
  # way that happens — `--steps 0` is a reasonable thing for a caller to pass.
  def test_a_run_with_no_budget_summarises_cleanly_instead_of_failing
    jev = ScriptedJev.new([], sleeper: @clock.method(:sleep))
    server = Wrangle::SessionServer.new(@socket, {}, session: dedicated, jev:, **timing)
    @thread = Thread.new { server.run }
    sleep 0.02 until File.socket?(@socket)
    client = Wrangle::SessionClient.new(@socket)

    value = client.call("run", goal: "Nothing to do", plan: ["A leg"], execute: true,
                               settle: 0, steps: 0).fetch("value")

    assert_empty value["steps"]
    assert_nil value["stopped"]
    assert_equal 1, value["legs"]
    assert_empty jev.asked, "no budget means nothing was asked of the model"
  end

  def test_an_op_the_server_does_not_have_is_refused_by_name
    reply = serving.call("teleport")

    refute reply["ok"]
    assert_match(/Unknown op "teleport"/, reply["error"])
  end

  # A settle that is told what to look for and gets it on the second read, not the first: the text
  # arrives while the page is still moving, which is the case the whole mechanism exists for.
  def test_text_that_arrives_mid_settle_ends_the_settle
    client = serving(drifts: 500, appears_after: 2, appears: "Gate B12")
    client.call("observe")

    value = client.call("act", ref: 1, text: "Lisbon", settle: 10, expect: "Gate B12").fetch("value")

    assert value["changed"]
  end

  # Watching stops at the first pair of reads that agree, because there is nothing further to learn
  # from a page that has held still. A page that has not held still is read again for as long as the
  # answer takes — which is the only case where the second read is worth the Apple Events.
  def test_a_page_that_keeps_moving_is_read_again_for_as_long_as_the_answer_takes
    # Keep one real concurrent wait here: accelerated deadline tests should not turn the watcher into
    # a scheduling assertion. The margin lets several bridge reads finish even under a loaded runner.
    server = seam([{ operation: "CLICK", target: "Find stays", confidence: 0.9 }],
                  thinks_for: 0.5, think_sleeper: Kernel.method(:sleep), drifts: 500)
    server.observe!

    before = reads
    server.decide({ "goal" => "Press it" })

    assert_operator reads - before, :>, 2, "a moving page should be looked at more than twice"
  end

  # The run loop reaches `decide` in process; the CLI reaches it over the socket. They are the same
  # decision, and the socket is the path a caller stepping through a page by hand actually takes.
  def test_a_decision_can_be_asked_for_over_the_socket
    session = dedicated
    server = Wrangle::SessionServer.new(
      @socket, {}, session:,
                   jev: ScriptedJev.new([{ operation: "CLICK", target: "Find stays", confidence: 0.9 }],
                                        sleeper: @clock.method(:sleep)), **timing
    )
    @thread = Thread.new { server.run }
    sleep 0.02 until File.socket?(@socket)
    client = Wrangle::SessionClient.new(@socket)
    client.call("observe")

    value = client.call("decide", goal: "Press it").fetch("value")

    assert_equal "CLICK", value["operation"]
    assert_equal "Find stays", value["action"]
    refute value["executed"], "deciding is not doing"
  end

  # A poisoned session refuses to close its window, and that refusal is correct — but it must not
  # take the server down with it or leave the socket behind for the next caller to trip over.
  def test_a_session_that_refuses_to_close_still_lets_the_server_leave
    client = serving(close_fails: true)
    client.call("observe")

    client.call("close")
    @thread.join(2)

    refute_path_exists @socket
  end

  def test_closing_is_a_reply_before_it_is_a_shutdown
    client = serving

    assert_equal({ "closing" => true }, client.call("close").fetch("value"))
  end

  # Closing takes the socket with it: a stale socket file is a session that looks alive and is not.
  def test_closing_takes_the_socket_with_it
    client = serving
    client.call("close")

    @thread.join(2)

    refute_path_exists @socket
  end

  # The other way out: once the socket file is gone, nobody can send `close`, so the server must
  # notice on its own instead of waiting in accept forever.
  def test_a_server_nobody_can_reach_leaves
    server = Wrangle::SessionServer.new(@socket, { "socket_check" => 0.01 }, session: dedicated, **timing)
    @thread = Thread.new { server.run }
    @thread.report_on_exception = false
    sleep 0.02 until File.socket?(@socket)

    File.delete(@socket)

    assert @thread.join(2), "the server kept waiting for a client that can never connect"
  end

  # A server that fails before it binds has no socket to watch, but still clears the files the CLI
  # wrote for it, so the next caller does not wait on a session that never started.
  def test_a_server_that_fails_to_start_clears_its_files
    File.write("#{@socket}.pid", "123\n")
    server = Wrangle::SessionServer.new(@socket, { "backend" => "mcp", "window_id" => 1 })

    assert_raises(ArgumentError) { server.run }
    refute_path_exists @socket
    refute_path_exists "#{@socket}.pid"
  end

  # --- the client side ---------------------------------------------------------------------------

  def test_awaiting_a_start_returns_once_the_server_answers
    client = serving

    assert_nil client.await_start(@thread, within: 5)
  end

  # A server that has exited will never answer, and waiting out the deadline for it only delays the
  # error that its log already holds.
  def test_awaiting_a_server_that_exited_says_so_at_once
    server = Process.detach(Process.spawn(RbConfig.ruby, "--disable-gems", "-e", "exit 5"))
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    error = assert_raises(Wrangle::SessionStartError) do
      Wrangle::SessionClient.new(@socket).await_start(server, within: 60)
    end

    assert_match(/exited before it started \(exit status 5\)/, error.message)
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 10
  end

  def test_awaiting_a_server_that_was_killed_names_the_signal
    pid = Process.spawn("sleep", "30")
    server = Process.detach(pid)
    Process.kill("TERM", pid)
    server.join(5)

    error = assert_raises(Wrangle::SessionStartError) do
      Wrangle::SessionClient.new(@socket).await_start(server, within: 60)
    end

    assert_match(/killed by signal #{Signal.list.fetch("TERM")}/, error.message)
  end

  # Alive but silent past any legitimate start means stuck. Say which process is still holding on.
  def test_awaiting_a_live_server_that_never_listens_stops_at_the_deadline
    pid = Process.spawn("sleep", "30")
    server = Process.detach(pid)

    error = assert_raises(Wrangle::SessionStartError) do
      Wrangle::SessionClient.new(@socket).await_start(server, within: 0.2)
    end

    assert_match(/did not start within 0.2 seconds, and its server \(pid #{pid}\) is still running/, error.message)
  ensure
    Process.kill("KILL", pid) if pid
    server&.join(5)
  end

  def test_a_server_that_hangs_up_without_replying_is_reported_not_silently_nil
    listener = UNIXServer.new(@socket)
    # Reads the request before hanging up. Closing without reading is a different failure — the write
    # itself gets EPIPE — and both have to end the same way, so the second case follows.
    Thread.new { listener.accept.then { |c| c.gets and c.close } }

    error = assert_raises(Wrangle::BridgeError) { Wrangle::SessionClient.new(@socket).call("status") }

    assert_match(/closed without replying/, error.message)
  ensure
    listener&.close
  end

  # The session was there when the connection opened and gone before the request was even read. A
  # caller should not have to know the difference between that and a reply that never came.
  def test_a_session_that_dies_before_reading_the_request_is_reported_the_same_way
    listener = UNIXServer.new(@socket)
    Thread.new { listener.accept.close }

    error = assert_raises(Wrangle::BridgeError) do
      10.times { Wrangle::SessionClient.new(@socket).call("status") }
    end

    assert_match(/closed without replying/, error.message)
  ensure
    listener&.close
  end

  def test_running_is_false_for_a_socket_with_nothing_behind_it
    refute_predicate Wrangle::SessionClient.new(File.join(@tmpdir, "nothing.sock")), :running?
  end

  # A socket file is not a session. Something has to be listening, and it has to answer.
  def test_running_is_false_for_a_socket_that_does_not_answer
    listener = UNIXServer.new(@socket)
    accepting = Thread.new { loop { listener.accept.close } }
    accepting.report_on_exception = false # It is killed by the ensure below; that is not news.

    refute_predicate Wrangle::SessionClient.new(@socket), :running?
  ensure
    listener&.close
  end

  def test_running_is_true_once_a_server_answers
    serving

    assert_predicate Wrangle::SessionClient.new(@socket), :running?
  end

  # --- when the server itself is wrong -------------------------------------------------------------

  # A bug is still a reply. The client is blocked on a socket read, so a server that dies here hangs
  # the caller forever instead of telling it anything.
  def test_a_bug_in_the_server_is_reported_instead_of_hanging_the_caller
    session = dedicated
    session.define_singleton_method(:observe) { raise NoMethodError, "undefined method 'fetch' for nil" }
    server = Wrangle::SessionServer.new(@socket, {}, session:, **timing)
    @thread = Thread.new { server.run }
    sleep 0.02 until File.socket?(@socket)

    reply = Wrangle::SessionClient.new(@socket).call("observe")

    refute reply["ok"]
    assert_equal "NoMethodError", reply["class"]
    assert_match(/internal error/, reply["error"])
    assert reply["terminal"], "the session is suspect after a bug, so it does not pretend otherwise"
  end

  # --- the options the server is started with --------------------------------------------------

  # The MCP backend drives its own automation tab, so there is no window of yours for it to take
  # over. Saying so beats opening something the caller did not ask for.
  def test_attaching_with_the_mcp_backend_is_refused_before_anything_is_started
    server = Wrangle::SessionServer.new(@socket, { "backend" => "mcp", "window_id" => 4242 })

    error = assert_raises(ArgumentError) { server.send(:start_session) }

    assert_match(/cannot attach/, error.message)
  end

  # The CDP backend drives a browser it did not start, so it has to be told where that browser
  # listens before it can open anything.
  def test_the_cdp_backend_is_refused_without_an_endpoint
    server = Wrangle::SessionServer.new(@socket, { "backend" => "cdp", "url" => "https://fixture.test/" })

    error = assert_raises(ArgumentError) { server.send(:start_session) }

    assert_match(/needs an endpoint/, error.message)
  end

  # A CDP session owns the target it opened, and reports it as its window.
  def test_the_cdp_backend_opens_a_target_and_reports_it_as_the_window
    Dir.mktmpdir("wrangle-cdp-session") do |directory|
      fake = FakeCdp.new(listen: File.join(directory, "cdp.sock"), page_reply: FakeCdp.observation).start
      begin
        server = Wrangle::SessionServer.new(
          @socket, { "backend" => "cdp", "cdp" => fake.endpoint, "url" => "https://fixture.test/new" }, **timing
        )
        @thread = Thread.new { server.run }
        @thread.abort_on_exception = false
        sleep 0.02 until File.socket?(@socket)
        client = Wrangle::SessionClient.new(@socket)

        status = client.call("status").fetch("value")
        assert_equal "cdp", status["backend"]
        assert_equal "TARGET-NEW-1", status["window_id"]
        assert status["owned"]
        assert_equal "https://fixture.test/new", client.call("observe").dig("value", "url")
      ensure
        fake.stop
      end
    end
  end

  def test_the_backend_is_reported_as_the_one_that_was_asked_for
    session = dedicated
    server = Wrangle::SessionServer.new(@socket, { "backend" => "mcp" }, session:, **timing)
    @thread = Thread.new { server.run }
    sleep 0.02 until File.socket?(@socket)

    assert_equal "mcp", Wrangle::SessionClient.new(@socket).call("status").dig("value", "backend")
  end

  def test_the_socket_path_follows_the_home_the_caller_set
    original = ENV.fetch("WRANGLE_HOME", nil)
    ENV["WRANGLE_HOME"] = "/tmp/wrangle-home-test"

    assert_equal "/tmp/wrangle-home-test/work.sock", Wrangle::SessionServer.socket_path("work")
  ensure
    ENV["WRANGLE_HOME"] = original
  end

  # --- the protocol itself -----------------------------------------------------------------------

  # A connection that opens and says nothing is a port scan, a dropped client, or a health check.
  # The server closes it and carries on; anything else lets a stray connection end the session.
  def test_a_connection_that_says_nothing_is_dropped_without_ending_the_session
    client = serving
    UNIXSocket.new(@socket).close

    assert_equal "dedicated", client.call("status").dig("value", "mode")
  end

  def test_a_line_that_is_not_json_is_refused_without_ending_the_session
    client = serving
    socket = UNIXSocket.new(@socket)
    socket.puts("this is not json")
    reply = JSON.parse(socket.gets)
    socket.close

    refute reply["ok"]
    assert_equal "dedicated", client.call("status").dig("value", "mode")
  end

  def test_text_is_returned_whole_for_the_caller_to_filter
    client = serving
    client.call("observe")
    assert_includes client.call("text").dig("value", "text"), "slow down"
  end

  # The viewport is what is on screen. A reader asking for the page wants all of it, and in pages.
  def test_full_text_is_the_whole_page_with_where_this_part_sits
    client = serving
    client.call("observe")
    value = client.call("text", full: true, offset: 0, limit: 30)["value"]

    assert_equal 30, value["text"].length
    assert_operator value["total"], :>, 30
    assert_includes client.call("text", full: true, offset: 30)["value"]["text"], "Paragraph 50"
  end

  def test_a_screenshot_on_a_backend_without_one_is_refused_but_not_terminal
    reply = serving.call("screenshot")
    assert_equal "Unsupported", reply["class"]
    refute reply["terminal"]
  end

  # A dialog is reported once, when it happens, rather than on every observation after it.
  def test_dialogs_are_reported_when_they_appear_and_not_again
    client = serving(dialogs: [{ "type" => "confirm", "message" => "Delete?", "answer" => "cancel", "at" => 1 }])

    assert_equal "Delete?", client.call("observe").dig("value", "dialogs", 0, "message")
    refute client.call("observe")["value"].key?("dialogs")
  end

  # A window shot has the toolbar above the page and is taken at the screen's scale; a viewport shot
  # is the page alone. Each control gets one box, numbered with its first ref.
  def test_screenshot_boxes_map_page_pixels_to_the_picture
    server = Wrangle::SessionServer.new(@socket, {}, session: Object.new)
    page = { "w" => 800, "h" => 600, "ow" => 800, "oh" => 680,
             "actions" => [{ "node" => 7, "rect" => { "x" => 10, "y" => 20, "w" => 100, "h" => 30 } },
                           { "node" => 7, "rect" => { "x" => 10, "y" => 20, "w" => 100, "h" => 30 } },
                           { "node" => 9, "rect" => { "x" => 0, "y" => 0, "w" => 50, "h" => 10 } },
                           { "id" => "wait", "kind" => "wait" }] }

    window = server.send(:boxes, page, "window", [1600, 1360])
    assert_equal([1, 3], window.map { _1["ref"] })
    assert_equal({ "ref" => 1, "x" => 20.0, "y" => 200.0, "w" => 200.0, "h" => 60.0 }, window.first)

    viewport = server.send(:boxes, page, "viewport", [800, 600])
    assert_equal({ "ref" => 1, "x" => 10.0, "y" => 20.0, "w" => 100.0, "h" => 30.0 }, viewport.first)
  end

  # A close-up of one control or one area comes back at the picture's resolution, enlarged, and
  # never by changing the page or the browser.
  class ShotSession
    def initialize(page) = @page = page
    def observe = @page

    def screenshot(path)
      File.binwrite(path, SessionServerTest.png(400, 340))
      { "path" => path, "frame" => "window" }
    end
  end

  def self.png(width, height)
    split = height * 3 / 4
    rows = ([0] + ([200, 40, 40] * width)).pack("C*") * split
    rows << (([0] + ([20, 60, 220] * width)).pack("C*") * (height - split))
    chunk = ->(type, data) { [data.bytesize].pack("N") + type + data + [Zlib.crc32(type + data)].pack("N") }
    "\x89PNG\r\n\x1a\n".b + chunk.call("IHDR", [width, height, 8, 2, 0, 0, 0].pack("NNCCCCC")) +
      chunk.call("IDAT", Zlib::Deflate.deflate(rows)) + chunk.call("IEND", "")
  end

  def color_client
    session = dedicated
    page = session.observe.merge("w" => 200, "h" => 150, "ow" => 200, "oh" => 170)
    page["actions"].first["rect"] = { "x" => 50, "y" => 100, "w" => 60, "h" => 10 }
    page["actions"][1].delete("rect")
    session.define_singleton_method(:observe) { page }
    session.define_singleton_method(:screenshot) { |path| ShotSession.new(page).screenshot(path) }
    serving(session:)
  end

  def test_color_samples_the_unpadded_ref_and_reads_its_node
    needs_swift
    value = color_client.call("color", ref: 1).fetch("value")
    assert_equal "#C82828", value.dig("page", "background", "hex")
    assert_equal "#C82828", value.dig("pixels", "center")
    assert_equal([0.75, 0.25], value.dig("pixels", "dominant").map { _1["share"] })
    assert_equal(%w[#C82828 #143CDC], value.dig("pixels", "dominant").map { _1["hex"] })
    assert(page_ops.any? { _1["op"] == "colors" && _1["node"] })
  end

  def test_color_region_and_errors
    needs_swift
    client = color_client
    value = client.call("color", region: "0,0.8,1,0.2").fetch("value")
    refute value.key?("page")
    assert_equal "#143CDC", value.dig("pixels", "center")
    [{}, { ref: 1, region: "0,0,1,1" }, { ref: 2 }, { ref: 99 }, { region: "bad" }].each do |params|
      assert_equal "ArgumentError", client.call("color", **params)["class"]
    end
  end

  def test_color_reads_the_masked_picture
    needs_swift
    server = Wrangle::SessionServer.new(@socket, {}, session: ShotSession.new({}))
    server.define_singleton_method(:mask_secrets) do |path, _frame|
      mask = { "ref" => 1, "mask" => true, "x" => 0, "y" => 0, "w" => 400, "h" => 340 }
      Wrangle::Annotator.annotate(path, path, [mask], size: [400, 340])
    end
    value = server.send(:color, { "region" => "0.1,0.7,0.1,0.1" })
    assert_equal "#000000", value.dig("pixels", "center")
  end

  def test_color_cli
    needs_swift
    color_client
    exe = File.expand_path("../exe/wrangle", __dir__)
    command = [RbConfig.ruby, exe, "color", "--session", "test", "--ref", "1"]
    output = IO.popen([{ "WRANGLE_HOME" => @tmpdir }, *command], &:read)
    assert_equal "page    background #C82828\npixels  #C82828 75% · #143CDC 25% (center #C82828)\n", output
  end

  def test_steps_limit_shots_before_delivery
    client = scripted_client
    reply = client.call("steps", steps: ([{ ref: 1, shot: true }] * 8) + [{ ref: 1, shot: "window" }])
    assert_equal "ArgumentError", reply["class"]
    assert_includes reply["error"], "8 shots"
    assert_empty @deliveries
  end

  def test_batch_captures_masked_tiles_in_step_order
    needs_swift
    page = dedicated.observe.merge("w" => 200, "h" => 150, "ow" => 200, "oh" => 170)
    page["actions"].first["rect"] = { "x" => 50, "y" => 40, "w" => 60, "h" => 20 }
    session = ShotSession.new(page)
    events = []
    session.define_singleton_method(:act) { |*, **| events << :act }
    server = Wrangle::SessionServer.new(@socket, {}, session:, **timing)
    server.define_singleton_method(:mask_secrets) do |*args|
      events << :mask
      super(*args)
    end
    server.define_singleton_method(:zoom) do |*args|
      events << :crop
      super(*args)
    end
    tiles = []
    server.define_singleton_method(:batch_sheet) do |images|
      tiles.concat(images)
      super(images)
    end
    server.observe!
    list = [{ "ref" => 1, "shot" => true }, { "ref" => 1 }, { "ref" => 1, "shot" => "window" }]
    result = server.send(:steps, { "steps" => list })
    assert_equal([0, nil, 1], result["steps"].map { _1["shot"] })
    assert_equal %i[act mask crop act act mask], events
    assert_equal(["step 1 fill", "step 3 fill"], tiles.map { _1[:label] })
    assert_equal([1200, 400], tiles.map { Wrangle::Annotator.png_size(_1[:path]).max })
    assert_equal [1600, 540], Wrangle::Annotator.png_size(result["sheet"])
  end

  def test_zoom_cuts_out_one_control_or_area_and_enlarges_it
    needs_swift
    page = { "w" => 200, "h" => 150, "ow" => 200, "oh" => 170,
             "actions" => [{ "node" => 1, "rect" => { "x" => 50, "y" => 40, "w" => 60, "h" => 20 } }] }
    server = Wrangle::SessionServer.new(@socket, {}, session: ShotSession.new(page))
    path = File.join(@tmpdir, "shot.png")

    by_ref = server.send(:screenshot, { "path" => path, "ref" => 1 })

    assert_equal File.join(@tmpdir, "shot-zoom.png"), by_ref["path"]
    assert_equal({ "x" => 76, "y" => 96, "w" => 168, "h" => 88 }, by_ref["zoom"], "padded, in picture pixels")
    assert_equal 1200, Wrangle::Annotator.png_size(by_ref["path"]).max

    by_region = server.send(:screenshot, { "path" => path, "region" => "0.5,0.5,0.5,0.5" })

    assert_equal({ "x" => 200, "y" => 170, "w" => 200, "h" => 170 }, by_region["zoom"])
    assert_raises(ArgumentError) { server.send(:screenshot, { "path" => path, "ref" => 9 }) }
    assert_raises(ArgumentError) { server.send(:screenshot, { "path" => path, "region" => "0.5,0.5,2,0.1" }) }
    assert_raises(ArgumentError) { server.send(:screenshot, { "path" => path, "region" => "middle" }) }
  end

  def test_an_unknown_op_is_refused_rather_than_guessed
    reply = serving.call("teleport")
    assert_equal "ArgumentError", reply["class"]
    assert_match(/Unknown op/, reply["error"])
  end

  def test_close_ends_the_session_and_removes_the_socket
    client = serving
    assert client.call("close").dig("value", "closing")
    @thread.join(3)
    refute File.socket?(@socket), "the socket must not outlive the session"
  end

  def test_a_missing_session_is_a_clear_bridge_error
    client = Wrangle::SessionClient.new(File.join(@tmpdir, "absent.sock"))
    refute_predicate client, :running?
    error = assert_raises(Wrangle::BridgeError) { client.call("status") }
    assert_match(/No wrangle session/, error.message)
  end
end
