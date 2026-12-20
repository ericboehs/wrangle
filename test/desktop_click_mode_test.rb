# frozen_string_literal: true

require "test_helper"

# Click mode's operations go through the same deterministic gate as native ones.
class DesktopClickModeTest < Minitest::Test
  def setup
    @policy = Wrangle::DesktopPolicy.new
    @scope = Struct.new(:app).new("Finder")
  end

  def assess(operation, label, role: "image", folder: false)
    @policy.assess(scope: @scope, candidate: { "role" => role, "label" => label, "folder" => folder }, operation:)
  end

  def test_return_always_asks
    assert assess("KEY_RETURN", "draft.txt").consequential
    refute assess("KEY_ESCAPE", "draft.txt").consequential
  end

  def test_open_requires_a_clear_folder_signal
    refute assess("SELECT", "draft.txt").consequential
    assert assess("OPEN", "draft.txt").consequential
    assert assess("OPEN", "Unknown").consequential
    refute assess("OPEN", "Reports", folder: true).consequential
    # A role or subrole named folder is not a signal (macOS has none); only the helper's AXURL check is.
    assert assess("OPEN", "Reports", role: "AXFolder").consequential
    %w[app command sh pkg dmg tool workflow scpt applescript terminal].each do |suffix|
      assert assess("OPEN", "Launch.#{suffix.upcase}", folder: true).consequential
    end
    assert assess("OPEN", "Delete", role: "button").consequential
    assert_equal "scope_violation", assess("OPEN", "Close window", role: "button").classification
  end

  def test_the_observation_offers_click_mode_operations_the_helper_reports
    assert_includes Wrangle::DesktopEffect::OPERATIONS, "SELECT"
    assert_includes Wrangle::UiSkill::STEP_OPERATIONS, "KEY_RETURN"
  end
end
