# frozen_string_literal: true

require "test_helper"

# Serial: these tests vary process-wide pointer and drag settings.
class SafariGesturesTest < Minitest::Test
  include BridgeHelpers

  def with_settings(settings)
    original = settings.keys.to_h { |key| [key, ENV.fetch(key, nil)] }
    ENV.update(settings)
    yield
  ensure
    ENV.update(original)
  end

  def requests = traced("eval").map { JSON.parse(_1.fetch("payload")) }

  def test_scroll_amount_and_default_distance
    session = dedicated
    page = session.observe
    scroll = find(page, "Scroll down")
    assert_equal 800 / 2, scroll["delta"]
    [0.09, 5.1, "1", false, Float::NAN].each do |amount|
      error = assert_raises(ArgumentError) { session.act(scroll, page, amount:) }
      assert_match(/0.1 to 5/, error.message)
    end
    error = assert_raises(ArgumentError) { session.act(find(page, "Find stays"), page, amount: 1) }
    assert_match(/requires a scroll/, error.message)
    session.act(scroll, page, amount: 0.1)
    assert_equal 80, session.observe.dig("scroll", "y")
  end

  def test_scroll_timeout_scales_with_screens
    session = dedicated
    assert_in_delta 1.2, session.send(:scroll_timeout, nil) # never shorter than before
    assert_in_delta 1.8, session.send(:scroll_timeout, 3)
    assert_in_delta 2.6, session.send(:scroll_timeout, 5)
    assert_in_delta 3, session.send(:scroll_timeout, 10)
  end

  def test_scroll_waits_for_two_matching_positions_only_with_pointer
    session = dedicated
    page = session.observe
    session.act(find(page, "Scroll down"), page)
    refute requests.last.key?("smooth")
    assert_equal "act", requests.last["op"]
    with_settings("WRANGLE_SHOW_POINTER" => "1", "WRANGLE_OVERLAY_FIFO" => "/dev/null") do
      page = session.observe
      session.act(find(page, "Scroll down"), page)
      assert requests.reverse.find { _1["op"] == "act" }["smooth"]
      assert_equal(%w[viewport act scroll_y scroll_y scroll_y scroll_y], requests.last(6).map { _1["op"] })
    end
  end

  def test_drag_is_opt_in_and_uses_the_current_screen_rect
    session = dedicated
    refute(session.observe["actions"].any? { _1["kind"] == "drag" })
    Dir.mktmpdir do |dir|
      script = File.join(dir, "drag")
      File.write(script, "#!/bin/sh\necho \"$@\" >> \"$0.log\"\n", mode: "w", perm: 0o700)
      with_settings("WRANGLE_DRAG" => "1", "WRANGLE_DRAG_COMMAND" => script) do
        page = session.observe
        action = find(page, "Drag to look around in canvas")
        [nil, "right", "up", "down"].each { |direction| session.act(action, page, direction:) }
        assert_equal ["500 300 300 300", "500 300 700 300", "500 300 500 180", "500 300 500 420"],
                     File.readlines("#{script}.log", chomp: true)
        assert_raises(ArgumentError) { session.act(action, page, direction: "diagonal") }
        ENV["WRANGLE_DRAG_COMMAND"] = "/usr/bin/false"
        error = assert_raises(Wrangle::StalePage) { session.act(action, page) }
        assert_match(/Something else is over the frame/, error.message)
      end
    end
  end
end
