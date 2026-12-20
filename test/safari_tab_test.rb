# frozen_string_literal: true

require "test_helper"

# A lookup tab beside another session's page: the tab session opens and closes only its own tab, and
# the window's own session keeps working while every extra tab is Wrangle's, but still stops the
# moment the user adds one of their own.
class SafariTabTest < Minitest::Test
  include BridgeHelpers

  def setup
    super
    @home = Dir.mktmpdir("wrangle-tabs")
    @saved_home = ENV.fetch("WRANGLE_HOME", nil)
    ENV["WRANGLE_HOME"] = @home
  end

  def teardown
    super
    ENV["WRANGLE_HOME"] = @saved_home
    FileUtils.rm_rf(@home)
  end

  def test_a_tab_session_opens_beside_the_page_and_closes_only_its_tab
    windows = [{ url: FIXTURE_URL, window_id: 4242, tabs: 1 }]
    session = track(Wrangle::Safari.new(url: FIXTURE_URL, in_window: 4242, bridge: bridge(windows:), timing: @clock))

    assert_equal "tab", session.mode
    assert_equal 2, session.tab_index
    assert_equal 1, Wrangle::TabRegistry.count(4242)
    assert_equal FIXTURE_URL, session.observe["url"]

    session.close

    assert_equal 1, traced("close_tab").length
    assert_empty traced("close"), "the window and its other tab stay"
    assert_equal 0, Wrangle::TabRegistry.count(4242)
  end

  def test_the_window_session_keeps_working_beside_a_registered_lookup_tab
    session = dedicated(add_tab_after: 1)
    # A tab session registers before its tab exists, then the tab opens in front.
    record = Wrangle::TabRegistry.register(session.window_id)

    assert_equal FIXTURE_URL, session.observe["url"], "switches back to its own tab and carries on"
    assert_equal FIXTURE_URL, session.observe["url"]

    Wrangle::TabRegistry.unregister(record)
    error = assert_raises(Wrangle::ScopeLost) { session.observe }
    assert_match(/2 tabs/, error.message, "an unaccounted tab is the user's: the session stops")
  end

  def test_a_tab_needs_a_window_and_takes_its_place
    assert_raises(ArgumentError) { Wrangle::Safari.new(url: FIXTURE_URL, in_window: "w", bridge: bridge) }
    assert_raises(ArgumentError) { Wrangle::Safari.new(url: FIXTURE_URL, in_window: 4242, display: 1, bridge: bridge) }
    assert_raises(ArgumentError) do
      Wrangle::Safari.new(url: FIXTURE_URL, window_id: 4242, in_window: 4242, bridge: bridge)
    end
  end

  def test_records_left_by_a_dead_process_count_for_nothing
    dir = File.join(Wrangle::TabRegistry.root, "77")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "999999999-dead"), "")

    assert_equal 0, Wrangle::TabRegistry.count(77)
    path = Wrangle::TabRegistry.register(77)

    assert_equal 1, Wrangle::TabRegistry.count(77)
    Wrangle::TabRegistry.unregister(path)
    Wrangle::TabRegistry.unregister(path) # twice is fine
    assert_equal 0, Wrangle::TabRegistry.count(77)
  end
end
