# frozen_string_literal: true

require "test_helper"

# `wrangle doctor` on Linux, with the desktop and Chromium replaced.
class LinuxDoctorTest < Minitest::Test
  Desktop = Struct.new(:reply) do
    def apps = reply.is_a?(Exception) ? raise(reply) : reply
  end

  Reader = Struct.new(:answer) do
    def check = answer
  end

  def report(reply, cdp: nil, ocr: ["off", "set it up"])
    Wrangle::LinuxDoctor.new(cdp:, atspi: Desktop.new(reply), ocr: Reader.new(ocr)).report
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
    assert_equal(%w[no no no off], found["checks"].map { _1["state"] })
    assert_equal "no bindings", found["checks"].first["note"]
  end

  def test_it_says_how_to_set_up_the_text_reader
    found = report({ "enabled" => true, "apps" => [] })
    assert_equal ["click by name", "off", "set it up"], found["checks"].last.values_at("name", "state", "note")

    found = report({ "enabled" => true, "apps" => [] }, ocr: ["ok", "can click by name"])
    assert_equal "ok", found["checks"].last["state"]
  end

  def test_the_text_reader_names_what_to_run_when_it_is_missing
    state, note = Wrangle::ScreenText.new(python: "/nowhere/python").check

    assert_equal "off", state
    assert_includes note, "pip install rapidocr onnxruntime"
    assert_includes note, "WRANGLE_OCR"
  end
end
