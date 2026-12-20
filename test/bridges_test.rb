# frozen_string_literal: true

require "test_helper"

# The transport is chosen in one place, so a session never has to know which bridge it is holding.
class BridgesTest < Minitest::Test
  # The default is the running Safari, which is a bridge the caller already knows how to make.
  def test_the_default_and_apple_events_choices_are_no_bridge_at_all
    assert_nil Wrangle::Bridges.for({})
    assert_nil Wrangle::Bridges.for({ "backend" => "jxa" })
  end

  def test_each_named_backend_builds_its_bridge
    assert_instance_of Wrangle::McpBridge, Wrangle::Bridges.for({ "backend" => "mcp" })

    bridge = Wrangle::Bridges.for({ "backend" => "cdp", "cdp" => "/tmp/chrome.sock" })
    assert_instance_of Wrangle::CdpBridge, bridge
    assert_equal "/tmp/chrome.sock", bridge.endpoint
  end

  # Driving an isolated Chromium is opt-in twice over: the backend, and where it listens.
  def test_the_cdp_backend_without_an_endpoint_is_refused
    error = assert_raises(ArgumentError) { Wrangle::Bridges.for({ "backend" => "cdp" }) }

    assert_match(/needs an endpoint/, error.message)
  end
end
