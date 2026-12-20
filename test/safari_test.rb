# frozen_string_literal: true

require "test_helper"

class SafariTest < Minitest::Test
  parallelize_me!
  include BridgeHelpers

  # --- scope ---------------------------------------------------------------------------------

  def test_a_dedicated_window_is_opened_observed_and_closed
    session = dedicated
    page = session.observe

    assert_equal "dedicated", session.mode
    assert_predicate session, :owned?
    assert_equal FIXTURE_URL, page["url"]
    assert_equal 64, page["fingerprint"].length
    assert_equal 1, traced("open").first["display"]

    session.close
    assert traced("close").first["owned"]
  end

  # An action is never delivered to a window hidden behind others: its request asks the bridge to
  # bring the window forward. Reads leave the screen alone, and WRANGLE_RAISE=0 turns it off.
  def test_actions_bring_their_window_forward_and_reads_do_not
    session = dedicated
    page = session.observe
    session.act(find(page, "Find stays"), page)
    by_op = traced("eval").group_by { |r| JSON.parse(r["payload"])["op"] }

    assert(by_op.fetch("act").all? { _1.dig("scope", "raise") == true })
    assert(by_op.fetch("observe").none? { _1.dig("scope", "raise") })
    refute Wrangle::Safari.raise?("WRANGLE_RAISE" => "0")
    assert Wrangle::Safari.raise?({})
  end

  def test_reads_are_cheap_but_binding_and_mutating_are_verified
    session = dedicated
    page = session.observe
    session.act(find(page, "Destination"), page, text: "Lisbon")
    page = session.observe
    session.act(find(page, "Find stays"), page)

    verified = traced("eval").group_by { |r| JSON.parse(r["payload"])["op"] }
                             .transform_values { |rs| rs.map { |r| r["verify"] }.uniq }
    assert_equal [true], verified["install"]
    assert_equal [true], verified["act"]
    assert_equal [false], verified["observe"]
    assert_equal [false], verified["guard"] # freshness for both the fill and the click
  end

  # A fill has a target, so it is checked against that target. Falling back to the whole-page marker
  # compares the title, every word of text, and every action on the page, which rejects a decision
  # about a search box because a price updated somewhere else.
  def test_anything_aimed_at_an_element_is_checked_against_that_element
    session = dedicated
    page = session.observe
    session.act(find(page, "Destination"), page, text: "Lisbon")

    assert_equal(%w[install observe guard act], page_ops.map { _1["op"] })
  end

  # Scrolling has no target, so only the page as a whole can speak for it.
  def test_an_action_with_no_target_falls_back_to_the_page_marker
    session = dedicated
    page = session.observe
    session.act(find(page, "Scroll down"), page)

    assert_includes page_ops.map { _1["op"] }, "marker"
  end

  def test_an_attached_window_is_never_closed_and_is_pinned_to_its_url
    session = handed_over
    session.observe

    refute_predicate session, :owned?
    scopes = traced("eval").map { |request| request["scope"] }
    assert(scopes.all? { |scope| scope["url"] == FIXTURE_URL })
    assert(scopes.all? { |scope| scope["tab_index"] == 1 })

    session.close
    assert_empty traced("close")
  end

  def test_a_second_safari_process_stops_the_session_before_any_window_is_touched
    error = assert_raises(Wrangle::Error) { dedicated(safari_instances: 2) }
    assert_match(/ambiguous/, error.message)
    assert_empty traced("open")
  end

  # The ambiguity is real but it is the caller's to accept, and safaridriver leaves extra processes
  # behind whether or not anyone wanted them.
  def test_the_second_safari_process_can_be_accepted_deliberately
    session = track(Wrangle::Safari.new(url: FIXTURE_URL, display: 1, allow_multiple_safari: true,
                                        bridge: bridge(safari_instances: 2)))

    assert_equal FIXTURE_URL, session.observe["url"]
  end

  # A ping that says nothing about instances is not a ping that says there are two.
  def test_a_ping_without_an_instance_count_is_not_treated_as_a_conflict
    session = dedicated(safari_instances: nil)

    assert_equal FIXTURE_URL, session.observe["url"]
  end

  def test_a_scope_change_ends_the_session_rather_than_finding_another_window
    # The window this session opened gains a tab: the user has reclaimed it, so the session stops.
    session = dedicated(grow_tabs_after: 2)
    session.observe

    error = assert_raises(Wrangle::ScopeLost) { session.observe }
    assert_match(/2 tabs/, error.message)
    assert_raises(Wrangle::ScopeLost) { session.observe }
    assert_raises(Wrangle::ScopeLost) { session.act({ "id" => "a3" }, { "actions" => [] }) }

    session.close # Refusing to close a window that is no longer exclusively ours is not an error.
    assert traced("close").first["owned"]
  end

  def test_a_replaced_document_is_refused_in_a_handed_over_tab
    session = handed_over(forget_epoch_after: 1)
    session.observe
    error = assert_raises(Wrangle::ScopeLost) { session.observe }
    assert_match(/replaced its document/, error.message)
  end

  def test_a_replaced_document_is_rebound_in_a_window_we_opened
    session = dedicated(forget_epoch_after: 1)
    session.observe
    assert_equal FIXTURE_URL, session.observe["url"]
  end

  def test_a_closed_session_refuses_everything
    session = dedicated
    session.close
    error = assert_raises(Wrangle::Error) { session.observe }
    assert_match(/closed/, error.message)
  end

  # --- actions -------------------------------------------------------------------------------

  def test_only_an_observed_action_with_matching_inputs_is_executed
    session = dedicated
    page = session.observe

    # Not the observed candidate: a hand-built action with the same id is still refused.
    assert_raises(ArgumentError) do
      session.act({ "id" => "a1", "kind" => "fill", "node" => 1, "label" => "Destination" }, page, text: "x")
    end
    assert_raises(ArgumentError) { session.act(find(page, "Destination"), page) }
    assert_raises(ArgumentError) { session.act(find(page, "Destination"), page, text: "x" * 2001) }
    assert_raises(ArgumentError) { session.act(find(page, "Find stays"), page, text: "unwanted") }
    assert_empty(page_ops.select { |op| op["op"] == "act" })
  end

  def test_each_action_kind_reaches_the_page_and_changes_it
    session = dedicated
    page = session.observe
    [["Destination", "Lisbon"], ["Category → Design", nil], ["Find stays", nil]].each do |label, text|
      assert session.act(find(page, label), page, text: text)["executed"]
      page = session.observe
    end
    assert_includes page["text"], "1 places in Lisbon"
  end

  def test_a_stale_decision_is_refused_before_anything_is_dispatched
    session = dedicated(guard_moved: "origin")
    page = session.observe

    assert_raises(Wrangle::StalePage) { session.act(find(page, "Destination"), page, text: "Porto") }
    assert_equal(0, page_ops.count { |op| op["op"] == "act" })
  end

  # Filling a field again overwrites it, so its own new text does not make the old decision stale.
  def test_filling_a_field_again_is_not_stale_because_of_its_own_text
    session = dedicated
    page = session.observe
    session.act(find(page, "Destination"), page, text: "Lisbon")
    session.act(find(page, "Destination"), page, text: "Porto")

    assert_equal(2, page_ops.count { |op| op["op"] == "act" })
  end

  def test_a_blocked_target_asks_for_a_new_observation
    session = dedicated(act: "blocked")
    page = session.observe
    assert_raises(Wrangle::StalePage) { session.act(find(page, "Find stays"), page) }
  end

  # --- what moved ----------------------------------------------------------------------------

  # A run spends about a third of a second re-deciding every time a guard rejects one, so which part
  # of the guard moved is the difference between a fixable cost and a mystery. Before these were told
  # apart, a query string being rewritten and a document being replaced read as the same line.
  def test_a_stale_decision_says_which_part_of_the_guard_moved
    { "origin" => "The document was replaced", "route" => "The page navigated elsewhere",
      "view" => "The page scrolled or resized", "form" => "A field elsewhere on the page changed",
      "self" => "The target itself changed", "scope" => "The content around the target changed",
      "gone" => "The target is gone" }.each do |moved, reason|
      session = dedicated(guard_moved: moved)
      page = session.observe
      error = assert_raises(Wrangle::StalePage) { session.act(find(page, "Find stays"), page) }

      assert_equal "#{reason}. Observe again.", error.message
    end
  end

  # A fill overwrites the field, so the field's own text changing under it (a page that keeps
  # rewriting it) is not staleness; the same element turning read-only, another field changing, or a
  # different element under the ref still is.
  def test_a_fill_ignores_the_targets_own_text_but_not_the_rest
    session = dedicated
    key = { "origin" => 1, "route" => "r", "view" => [0, 0], "form" => [[7, "old"], [8, "x"]] }
    guard = { "self" => [7, "textbox", "old", "old", nil, nil, false], "scope" => "old text around" }
    live_key = key.merge("form" => [[7, "new"], [8, "x"]])
    live = { "self" => [7, "textbox", "new", "new", nil, nil, false], "scope" => "new text around" }
    fill = lambda do |observed_pair, live_pair|
      session.difference(*[live_pair, observed_pair].map { Wrangle::FillGuard.overwritten(_1) })
    end

    assert_nil fill.call([key, guard], [live_key, live])
    assert_equal "A field elsewhere on the page changed", # what any other kind of act still sees
                 session.difference([live_key, live], [key, guard])
    assert_equal "A field elsewhere on the page changed",
                 fill.call([key, guard], [live_key.merge("form" => [[7, "new"], [8, "y"]]), live])
    other = live.merge("self" => [9, "textbox", "new", "new", nil, nil, false])

    refute_nil fill.call([key, guard], [live_key, other]) # a different element under the ref
    assert_equal "The target itself changed",
                 fill.call([key, guard], [live_key, live.merge("self" => [7, "textbox", "new", "new", nil, nil, true])])
    assert_equal ["not a hash", nil], Wrangle::FillGuard.overwritten(["not a hash", nil])
  end

  # The parts are reported outermost first. A replaced document explains every other difference, and
  # naming an inner one would send whoever reads it looking at the wrong thing.
  def test_the_outermost_difference_is_the_one_reported
    session = dedicated(guard_moved: %w[self scope origin])
    page = session.observe
    error = assert_raises(Wrangle::StalePage) { session.act(find(page, "Find stays"), page) }

    assert_equal "The document was replaced. Observe again.", error.message
  end

  # A status nobody wrote a rule for is the one case where Wrangle cannot know whether the page was
  # touched. It refuses to guess, and the session is over rather than quietly wrong.
  def test_an_unrecognised_outcome_poisons_the_session_rather_than_being_guessed_at
    session = dedicated(act: "nonsense")
    page = session.observe

    error = assert_raises(Wrangle::DeliveryUnknown) { session.act(find(page, "Find stays"), page) }

    assert_match(/"confused"/, error.message)
    assert_raises(Wrangle::Error) { session.observe }
  end

  # --- delivery ------------------------------------------------------------------------------

  def test_an_unconfirmed_action_poisons_the_session
    session = dedicated(act: "unconfirmed")
    page = session.observe

    assert_raises(Wrangle::DeliveryUnknown) { session.act(find(page, "Find stays"), page) }
    assert_raises(Wrangle::DeliveryUnknown) { session.observe }

    session.close
    # A session that may have mutated the page does not close the window it cannot describe.
    assert_empty traced("close")
  end

  def test_a_silent_action_is_resolved_by_reading_its_nonce_never_by_repeating_it
    session = dedicated(act: "finished_then_silent", request_timeout: 0.05)
    page = session.observe

    assert_equal "a3", session.act(find(page, "Find stays"), page)["executed"]
    assert_equal(1, page_ops.count { |op| op["op"] == "act" })
    assert_equal(1, page_ops.count { |op| op["op"] == "probe" })
  end

  def test_an_action_that_only_started_is_reported_as_unknown
    session = dedicated(act: "started_then_silent", request_timeout: 0.05)
    page = session.observe
    error = assert_raises(Wrangle::DeliveryUnknown) { session.act(find(page, "Find stays"), page) }
    assert_match(/without confirming/, error.message)
  end

  def test_an_action_the_page_never_recorded_is_reported_as_not_executed
    session = dedicated(act: "forgotten_then_silent", request_timeout: 0.05)
    page = session.observe

    error = assert_raises(Wrangle::Error) { session.act(find(page, "Find stays"), page) }
    assert_match(/never executed/, error.message)
    assert_equal FIXTURE_URL, session.observe["url"] # Nothing landed, so the session stays usable.
  end

  # --- actions the page offers but Wrangle will not dispatch -----------------------------------

  # Every one of these is a real action on a real observation, so the "was it observed" gate lets it
  # through. They are refused because they cannot be carried out, and refusing beats dispatching a
  # select with no value and hoping the page picks something.
  def test_an_offered_action_that_cannot_be_carried_out_is_refused_not_attempted
    broken = [
      { "id" => "x1", "kind" => "select", "node" => 3, "label" => "Sort by", "value" => nil },
      { "id" => "x2", "kind" => "scroll", "delta" => 0, "label" => "Scroll nowhere" },
      { "id" => "x3", "kind" => "click", "node" => "two", "label" => "Unnumbered button" },
      { "id" => "x4", "kind" => "teleport", "node" => 2, "label" => "Go somewhere" }
    ]
    session = dedicated(extra_actions: broken)
    page = session.observe

    broken.each do |action|
      assert_raises(ArgumentError, "#{action["label"]} should not be dispatched") do
        session.act(find(page, action["label"]), page)
      end
    end
    assert_empty(page_ops.select { |op| op["op"] == "act" })
  end

  def test_text_belongs_to_a_fill_and_to_nothing_else
    session = dedicated
    page = session.observe

    assert_raises(ArgumentError) { session.act(find(page, "Find stays"), page, text: "unwanted") }
    assert_raises(ArgumentError) { session.act(find(page, "Destination"), page, text: "") }
  end

  # --- waiting -------------------------------------------------------------------------------

  # Waiting is an action the model can choose, so it goes through the same gate as a click: it is
  # matched against the observation, and it reports back like anything else. It touches nothing.
  def test_waiting_is_an_action_and_changes_nothing
    session = dedicated
    page = session.observe

    result = session.act(find(page, "Wait for the page to update"), page)

    assert_equal "wait", result["executed"]
    assert_empty(page_ops.select { |op| op["op"] == "act" })
    assert_equal page["marker"], session.observe["marker"]
  end

  # --- refusing when the page cannot answer ----------------------------------------------------

  # A page mid-load answers a freshness check with something that is not "ok". Reading that as
  # "nothing changed" would wave a decision through against a document that is not there yet.
  def test_a_page_that_cannot_answer_is_not_treated_as_unchanged
    guarded = dedicated(loading_on: "guard")
    page = guarded.observe

    assert_equal "The page is still loading", guarded.moved(page, find(page, "Find stays"))

    # Targetless actions ask the whole page instead, and it can be mid-load too.
    markered = dedicated(loading_on: "marker")
    other = markered.observe

    assert_equal "The page is still loading", markered.moved(other, find(other, "Wait for the page to update"))
  end

  def test_an_action_whose_target_was_never_numbered_is_refused
    session = dedicated
    page = session.observe

    assert_equal "The target was never observed", session.moved(page, { "kind" => "click", "node" => "seven" })
  end

  # Two different unreadable payloads, two different readings. A missing guard means the element it
  # described is not there any more, which is worth saying; a guard that is present but the wrong
  # shape is not something to interpret, so it counts as a change and the decision is retaken.
  def test_an_unreadable_guard_counts_as_a_change
    session = dedicated
    page = session.observe
    action = find(page, "Find stays")

    assert_equal "The target is gone", session.moved(page.merge("guards" => {}), action)
    assert_equal "The page changed", session.moved(page.merge("guards" => { "2" => "not a hash" }), action)
    assert_equal "The page changed", session.moved(page.merge("page_key" => "not a hash"), action)
  end

  def test_a_page_that_has_not_moved_is_fresh
    session = dedicated
    page = session.observe

    assert session.fresh?(page, find(page, "Find stays"))
    assert session.fresh?(page)
    assert_nil session.moved(page)
  end

  # --- the block form ------------------------------------------------------------------------

  # Scope is the safety boundary, and the block form is the version of it that cannot be forgotten.
  def test_a_block_gets_the_session_and_the_window_is_closed_after_it
    session = nil
    Wrangle::Safari.open(FIXTURE_URL, display: 1, bridge: bridge) do |opened|
      session = opened

      assert_equal FIXTURE_URL, opened.observe["url"]
    end

    assert traced("close").first["owned"], "the window it opened should have been closed"
    assert_raises(Wrangle::Error) { session.observe }
  end

  # An exception is exactly when a window is most likely to be left behind.
  def test_the_window_is_closed_even_when_the_block_raises
    session = nil
    assert_raises(RuntimeError) do
      Wrangle::Safari.open(FIXTURE_URL, display: 1, bridge: bridge) do |opened|
        session = opened
        raise "the caller fell over"
      end
    end

    assert traced("close").first["owned"], "an exception is when a window is most likely left behind"
    assert_raises(Wrangle::Error) { session.observe }
  end

  def test_attach_without_a_block_returns_the_session
    windows = [{ url: FIXTURE_URL, window_id: 4242, tabs: 5 }]
    session = track(Wrangle::Safari.attach(window_id: 4242, url: FIXTURE_URL, bridge: bridge(windows: windows)))

    assert_equal "attach", session.mode
    assert_equal 4242, session.window_id
    assert_empty traced("close")
  end

  def test_without_a_block_the_session_is_returned_and_left_open
    session = track(Wrangle::Safari.open(FIXTURE_URL, display: 1, bridge: bridge))

    assert_equal "dedicated", session.mode
    assert_equal FIXTURE_URL, session.observe["url"]
    assert_empty traced("close")
  end

  # The bridge waits for the new window and then for its page, so its reply can take longer than the
  # page budget alone. Giving up at that budget left a window open that no session knew the id of.
  def test_open_waits_out_a_reply_slower_than_the_page_budget
    active = bridge(slow_on: "open", slow_seconds: 0.4)
    session = track(Wrangle::Safari.new(url: FIXTURE_URL, display: 1, bridge: active, load_timeout: 0.1,
                                        timing: @clock))

    assert_predicate session, :owned?
    assert_kind_of Integer, session.window_id
    sent = traced("open").first
    assert_in_delta 0.1, sent["load_timeout"]
    refute sent.key?("timeout"), "the reply deadline is the caller's, not a page budget for the bridge"
  end

  def test_attach_takes_a_block_too_and_hands_back_a_window_it_does_not_own
    windows = [{ url: FIXTURE_URL, window_id: 4242, tabs: 5 }]
    handled = nil
    Wrangle::Safari.attach(window_id: 4242, url: FIXTURE_URL, bridge: bridge(windows: windows)) do |session|
      handled = session

      assert_equal "attach", session.mode
      assert_equal 4242, session.window_id
    end

    # Handed back, not closed: it was never Wrangle's window to close.
    assert_empty traced("close")
    assert_raises(Wrangle::Error) { handled.observe }
  end

  # A document that reloaded between the read and the dispatch is a different document. The epoch is
  # checked before anything is sent, so this is the one kind of stale action that is provably
  # harmless — it is refused outright rather than resolved like an uncertain delivery.
  def test_an_action_aimed_at_a_document_that_reloaded_first_is_refused_before_dispatch
    session = dedicated(reload_before_act: true)
    page = session.observe

    error = assert_raises(Wrangle::StalePage) { session.act(find(page, "Find stays"), page) }

    assert_match(/changed before execution/, error.message)
  end

  # --- closing ------------------------------------------------------------------------------------

  # A close that fails for a reason nobody understands is raised. A close that fails because the
  # window is gone or is no longer exclusively ours is not: leaving it open is the right outcome, and
  # it is already covered by the tab-growth test.
  def test_a_close_that_fails_for_an_unexplained_reason_is_raised_not_swallowed
    session = dedicated(close_fails: true)
    session.observe

    assert_raises(Wrangle::BridgeCallError) { session.close }
  end

  def test_closing_twice_does_nothing_the_second_time
    session = dedicated
    session.observe
    session.close

    assert_nil session.close
    assert_equal 1, traced("close").length
  end

  # Opening positions the window as part of opening it. Taking over a window you already have is the
  # case that needs a separate move, and only when the caller actually asked for one — a window you
  # handed over should stay where you left it unless you said otherwise.
  def test_a_window_taken_over_is_only_moved_when_the_caller_asked
    windows = [{ url: FIXTURE_URL, window_id: 4242, tabs: 5 }]
    track(Wrangle::Safari.new(window_id: 4242, url: FIXTURE_URL, bridge: bridge(windows: windows))).observe

    assert_empty traced("bounds"), "nobody asked for it to move"

    moved = track(Wrangle::Safari.new(window_id: 4242, url: FIXTURE_URL, display: 1,
                                      bridge: bridge(windows: windows)))
    moved.observe

    assert_equal 1, traced("bounds").length
  end

  # `place` moves a window the session opened (the task page left, research right), and nothing else.
  def test_place_moves_only_a_window_the_session_opened
    windows = [{ url: FIXTURE_URL, window_id: 4242, tabs: 1 }]
    own = track(Wrangle::Safari.new(url: FIXTURE_URL, bridge: bridge(windows:)))

    assert_equal({ "bounds" => [800, 25, 800, 975] }, own.place([800, 25, 800, 975]))
    assert_equal [800, 25, 800, 975], own.bounds
    assert_raises(ArgumentError) { own.place([0, 0, 10]) }

    handed = track(Wrangle::Safari.new(window_id: 4242, url: FIXTURE_URL, bridge: bridge(windows:)))
    error = assert_raises(ArgumentError) { handed.place([0, 0, 800, 975]) }
    assert_match(/Only a window this session opened/, error.message)
  end

  # --- what the bridge hands back when a window opens --------------------------------------------

  # Every later scope check is against this id. Without one there is nothing to be scoped to, so the
  # session refuses to exist rather than proceeding unscoped.
  def test_a_window_with_no_id_is_not_a_window_to_work_in
    error = assert_raises(Wrangle::BridgeError) { dedicated(open_without_window_id: true) }

    assert_match(/no window_id/, error.message)
  end

  # An address, on the other hand, is allowed to arrive late — a window can be open before it has
  # navigated. The first observation pins it.
  def test_a_window_that_has_not_got_an_address_yet_is_pinned_by_its_first_observation
    session = dedicated(open_without_url: true)

    assert_equal FIXTURE_URL, session.observe["url"]
    assert_equal FIXTURE_URL, session.expected_url
  end

  # A ping that cannot be read cannot be read for an instance count either, and guessing there is
  # only one Safari is how a session ends up driving a window in a different process.
  def test_a_ping_that_is_not_a_reply_does_not_become_an_instance_count
    session = dedicated(ping_not_a_hash: true)

    assert_equal FIXTURE_URL, session.observe["url"]
  end

  # --- observations the page cannot make -------------------------------------------------------

  # Every field is load-bearing somewhere downstream. A snapshot missing one parses perfectly well
  # and then fails much further away, so it is refused here.
  def test_a_snapshot_missing_a_promised_key_is_not_an_observation
    session = dedicated(incomplete_state: true)

    error = assert_raises(Wrangle::BridgeError) { session.observe }

    assert_match(/incomplete observation/, error.message)
  end

  # A document that will not take the binding is a document that cannot be worked on. The loop gives
  # up at its deadline rather than spinning against a page that will never answer.
  def test_a_document_that_will_not_bind_gives_up_instead_of_spinning
    session = dedicated(install_fails: true)

    assert_raises(Wrangle::StalePage) { session.observe }
  end

  # --- what a targetless action is checked against ---------------------------------------------

  def test_a_targetless_action_notices_the_whole_page_moving
    session = dedicated
    page = session.observe
    session.act(find(page, "Find stays"), page) # Anything at all, so the marker moves.

    assert_equal "The page changed", session.moved(page, find(page, "Wait for the page to update"))
    assert_equal "The page changed", session.moved(page)
  end

  # --- when the outcome cannot be read back ------------------------------------------------------

  # The rule this protects: an action whose delivery is uncertain is never re-sent. Every one of
  # these ends the session instead, because a second click is the one mistake that cannot be undone.
  def test_an_action_whose_outcome_cannot_be_read_ends_the_session_rather_than_being_retried
    session = dedicated(act: "silent_then_unreadable", request_timeout: 0.05)
    page = session.observe

    error = assert_raises(Wrangle::DeliveryUnknown) { session.act(find(page, "Find stays"), page) }

    assert_match(/while an action was in flight/, error.message)
    assert_equal(1, page_ops.count { |op| op["op"] == "act" })
  end

  # The bridge dying mid-action is the same problem arriving by a different route. Whether it is
  # noticed as a dead process or as a probe that cannot be answered is a race between the exit and
  # the reaping, and is deliberately not asserted: both are correct and both end the same way.
  def test_a_bridge_that_dies_mid_action_is_never_asked_to_do_it_again
    session = dedicated(act: "started_then_dead", reusable: false)
    page = session.observe

    assert_raises(Wrangle::DeliveryUnknown) { session.act(find(page, "Find stays"), page) }
    assert_equal(1, page_ops.count { |op| op["op"] == "act" })
    assert_raises(Wrangle::Error) { session.observe }
  end

  # A session that may have mutated the page cannot describe what it would be closing, so it does
  # not close it. Leaving a window open is recoverable; closing the wrong one is not.
  def test_a_session_with_an_unknown_outcome_leaves_its_window_alone
    session = dedicated(act: "started_then_silent", request_timeout: 0.05)
    page = session.observe
    assert_raises(Wrangle::DeliveryUnknown) { session.act(find(page, "Find stays"), page) }

    session.close

    assert_empty traced("close")
  end

  # --- construction --------------------------------------------------------------------------

  def test_construction_arguments_are_validated_before_a_bridge_is_started
    assert_raises(ArgumentError) { Wrangle::Safari.new(url: "  ") }
    assert_raises(ArgumentError) { Wrangle::Safari.new(window_id: "26081") }
    assert_raises(ArgumentError) { Wrangle::Safari.new(url: FIXTURE_URL, display: 1, bounds: [0, 0, 10, 10]) }
    assert_raises(ArgumentError) { Wrangle::Safari.new(url: FIXTURE_URL, display: -1) }
    assert_raises(ArgumentError) { Wrangle::Safari.new(url: FIXTURE_URL, bounds: [0, 0, 10]) }
  end
end
