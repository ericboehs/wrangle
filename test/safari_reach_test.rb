# frozen_string_literal: true

require "test_helper"

# Keys, hovers, dialog answers, whole-page reads, and screenshots. Each widens what a session can do
# to a page, so each is held to the rule the rest of Wrangle keeps: only something the page was seen
# to offer, checked against what it was aimed at, and nothing a model composed.
class SafariReachTest < Minitest::Test
  parallelize_me!
  include BridgeHelpers

  ENTER = { "id" => "k1", "kind" => "key", "key" => "Enter", "node" => 1, "role" => "textbox",
            "label" => "Press Enter in Destination" }.freeze
  ESCAPE = { "id" => "escape", "kind" => "key", "key" => "Escape", "label" => "Press Escape" }.freeze
  HOVER = { "id" => "h1", "kind" => "hover", "node" => 2, "role" => "button", "label" => "Hover Find stays" }.freeze
  ALLOW = { "id" => "allow_confirm", "kind" => "dialog", "message" => "Delete everything?",
            "label" => "Allow the next confirm: \"Delete everything?\"" }.freeze

  def acts = page_ops.select { _1["op"] == "act" }

  def test_a_key_aimed_at_a_field_is_checked_against_that_field
    session = dedicated(extra_actions: [ENTER])
    page = session.observe
    session.act(find(page, ENTER["label"]), page)

    assert_equal(%w[install observe guard act], page_ops.map { _1["op"] })
    assert_equal "Enter", acts.first.dig("action", "key")
  end

  # Escape goes wherever the keyboard already is, so like a scroll only the page can vouch for it.
  def test_a_key_with_no_target_falls_back_to_the_page_marker
    session = dedicated(extra_actions: [ESCAPE])
    page = session.observe
    session.act(find(page, "Press Escape"), page)

    assert_includes page_ops.map { _1["op"] }, "marker"
    refute_includes page_ops.map { _1["op"] }, "guard"
  end

  # A page could offer anything. Wrangle presses the keys it knows, and a page that offers another is
  # refused before anything reaches it.
  def test_a_key_wrangle_does_not_press_is_refused_even_when_offered
    delete = ENTER.merge("id" => "k2", "key" => "Delete", "label" => "Press Delete")
    session = dedicated(extra_actions: [delete])
    page = session.observe

    assert_raises(ArgumentError) { session.act(find(page, "Press Delete"), page) }
    assert_empty acts
  end

  def test_a_hover_needs_an_observed_node
    nodeless = HOVER.merge("id" => "h2", "label" => "Hover nothing").except("node")
    session = dedicated(extra_actions: [nodeless])
    page = session.observe

    assert_raises(ArgumentError) { session.act(find(page, "Hover nothing"), page) }
    assert_empty acts
  end

  def test_a_hover_is_dispatched_and_does_not_unpin_a_lent_tab
    session = handed_over(extra_actions: [HOVER])
    page = session.observe
    session.act(find(page, HOVER["label"]), page)
    session.observe

    assert_equal "hover", acts.first.dig("action", "kind")
    assert(traced("eval").all? { _1.dig("scope", "url") == FIXTURE_URL })
  end

  def test_allowing_a_confirm_needs_the_message_the_page_asked
    blank = ALLOW.merge("id" => "allow_blank", "message" => "", "label" => "Allow blank")
    session = dedicated(extra_actions: [ALLOW, blank])
    page = session.observe

    assert_raises(ArgumentError) { session.act(find(page, "Allow blank"), page) }
    session.act(find(page, ALLOW["label"]), page)
    assert_equal "Delete everything?", acts.last.dig("action", "message")
  end

  # Only a window Wrangle opened may follow a link in place. A lent window is never asked to.
  def test_only_an_owned_window_follows_links_in_the_same_tab
    owned = dedicated
    page = owned.observe
    owned.act(find(page, "Find stays"), page)
    assert acts.last["same_tab"]

    FileUtils.rm_f(@trace)
    lent = handed_over
    page = lent.observe
    lent.act(find(page, "Find stays"), page)
    refute acts.last.key?("same_tab")
  end

  # --- reading -------------------------------------------------------------------------------

  def test_the_whole_page_is_read_a_page_at_a_time
    session = dedicated
    first = session.read(offset: 0, limit: 40)
    rest = session.read(offset: 40, limit: 100_000)

    assert_equal 40, first["text"].length
    assert_equal first["total"], first["text"].length + rest["text"].length
    assert_includes rest["text"], "Paragraph 50"
  end

  def test_a_read_refuses_a_nonsense_window
    session = dedicated
    assert_raises(ArgumentError) { session.read(offset: -1) }
    assert_raises(ArgumentError) { session.read(limit: 0) }
  end

  def test_a_read_is_capped_however_much_is_asked_for
    session = dedicated
    session.read(limit: 10_000_000)

    assert_equal 200_000, page_ops.find { _1["op"] == "read" }["limit"]
  end

  # --- giving a lent tab back ----------------------------------------------------------------

  def test_a_lent_tab_gets_its_dialogs_back_on_close
    session = handed_over
    session.observe
    session.close

    assert_includes page_ops.map { _1["op"] }, "release"
  end

  def test_an_owned_window_is_closed_rather_than_released
    session = dedicated
    session.observe
    session.close

    refute_includes page_ops.map { _1["op"] }, "release"
  end

  def test_a_session_whose_delivery_is_unknown_does_not_touch_the_page_again
    session = handed_over(act: "unconfirmed")
    page = session.observe
    assert_raises(Wrangle::DeliveryUnknown) { session.act(find(page, "Find stays"), page) }
    session.close

    refute_includes page_ops.map { _1["op"] }, "release"
  end

  # --- screenshots ---------------------------------------------------------------------------

  def test_a_backend_without_screenshots_says_so
    session = dedicated
    assert_raises(Wrangle::Unsupported) { session.screenshot(File.join(@tmpdir, "shot.png")) }
  end

  def test_a_screenshot_checks_the_scope_and_captures_exactly_that_window
    capture = fake_capture
    session = track(Wrangle::Safari.new(url: FIXTURE_URL, bridge: capturing_bridge(capture), timing: @clock))
    path = File.join(@tmpdir, "shots", "one.png")
    shot = session.screenshot(path)

    assert_equal path, shot["path"]
    assert_equal "png", File.read(path)
    assert_equal 1, traced("check").length
    assert_includes File.read("#{capture}.args"), "-l#{session.window_id}"
  end

  def test_a_screenshot_of_a_window_that_is_gone_ends_the_session
    capture = fake_capture
    session = track(Wrangle::Safari.new(url: FIXTURE_URL, bridge: capturing_bridge(capture, grow_tabs_after: 1),
                                        timing: @clock))
    assert_raises(Wrangle::ScopeLost) { session.screenshot(File.join(@tmpdir, "gone.png")) }
    assert_raises(Wrangle::ScopeLost) { session.observe }
  end

  def test_a_capture_that_produces_nothing_is_reported
    session = track(Wrangle::Safari.new(url: FIXTURE_URL, bridge: capturing_bridge("/usr/bin/true"), timing: @clock))
    error = assert_raises(Wrangle::BridgeError) { session.screenshot(File.join(@tmpdir, "empty.png")) }
    assert_match(/Screen Recording/, error.message)
  end

  private

  # Stands in for screencapture: records its arguments and writes a file at the path it was given.
  def fake_capture
    path = File.join(@tmpdir, "capture")
    File.write(path, "#!/bin/sh\necho \"$@\" > \"$0.args\"\nfor last; do :; done\nprintf png > \"$last\"\n")
    File.chmod(0o755, path)
    path
  end

  def capturing_bridge(capture, **config)
    @configs += 1
    path = File.join(@tmpdir, "config-#{@configs}.json")
    File.write(path, JSON.generate(config.merge(trace: @trace)))
    command = ["/usr/bin/env", "FAKE_BRIDGE_CONFIG=#{path}", RbConfig.ruby, "--disable-gems"]
    Wrangle::JxaBridge.new(command:, script: FAKE_BRIDGE, request_timeout: 5, startup_timeout: 10, capture:)
  end
end
