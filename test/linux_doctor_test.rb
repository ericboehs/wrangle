# frozen_string_literal: true

require "test_helper"

# `wrangle doctor` on Linux, with the desktop and Chromium replaced.
class LinuxDoctorTest < Minitest::Test
  Desktop = Struct.new(:reply) do
    def apps = reply.is_a?(Exception) ? raise(reply) : reply
  end

  def report(reply, cdp: nil)
    Wrangle::LinuxDoctor.new(cdp:, atspi: Desktop.new(reply)).report
  end

  def test_readable_apps_are_enough
    found = report({ "enabled" => true, "apps" => [{}, {}] })

    assert found["ready"]
    assert_equal ["ok", "2 apps can be read"], found["checks"].first.values_at("state", "note")
    assert_match(/remote-debugging-port/, found["checks"][1]["note"])
  end

  def test_it_says_how_to_turn_accessibility_on
    found = report({ "enabled" => false, "apps" => [] })

    refute found["ready"]
    assert_match(/wrangle atspi enable/, found["checks"].first["note"])
  end

  def test_what_is_out_of_reach_is_reported_and_not_raised
    found = report(Wrangle::DriverUnavailable.new("no bindings"), cdp: "/nowhere/chromium.sock")

    refute found["ready"]
    assert_equal(%w[no no no], found["checks"].map { _1["state"] })
    assert_equal "no bindings", found["checks"].first["note"]
  end
end
