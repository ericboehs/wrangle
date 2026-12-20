# frozen_string_literal: true

require "test_helper"

# Replayable steps record what was acted on the way an observation shows it, never text,
# selectors or coordinates, and they are refused on credential fields.
class SkillStepsTest < Minitest::Test
  def skill(steps)
    Wrangle::UiSkill.build(id: "settings-x", version: 1, title: "Open Displays", summary: "s",
                           apps: ["System Settings"], legs: ["Press Displays"], steps:)
  end

  def test_steps_round_trip
    built = skill([{ "leg" => 0, "operation" => "PRESS", "role" => "button", "label" => "Displays" }])
    assert_equal [{ "leg" => 0, "operation" => "PRESS", "role" => "button", "label" => "Displays" }], built.steps
    assert_equal built.steps, Wrangle::UiSkill.from_h(built.to_h).steps
  end

  def test_a_skill_without_steps_omits_them
    refute skill(nil).to_h.key?("steps")
  end

  def test_text_steps_name_their_source_and_never_carry_text
    ok = skill([{ "leg" => 0, "operation" => "SET_TEXT", "role" => "textfield", "label" => "Name",
                  "text_source" => "literal:note" }])
    assert_equal "literal:note", ok.steps.first["text_source"]
    assert_raises(Wrangle::SkillInvalid) do
      skill([{ "leg" => 0, "operation" => "SET_TEXT", "role" => "textfield", "label" => "Name",
               "text_source" => "Bench note 42" }])
    end
  end

  def test_credential_fields_unknown_fields_and_bad_legs_are_refused
    [{ "leg" => 0, "operation" => "PRESS", "role" => "button", "label" => "Show password" },
     { "leg" => 0, "operation" => "PRESS", "role" => "button", "label" => "OK", "selector" => "#ok" },
     { "leg" => 3, "operation" => "PRESS", "role" => "button", "label" => "OK" },
     { "leg" => 0, "operation" => "CLICK", "role" => "button", "label" => "OK" }].each do |step|
      assert_raises(Wrangle::SkillInvalid) { skill([step]) }
    end
  end

  def action(operation, label)
    { "operation" => operation, "role" => "row", "label" => label, "dispatch" => "delivered",
      "effect" => "verified", "leg" => 0 }
  end

  def test_adjacent_inverse_actions_cancel_only_on_the_same_target
    actions = [action("TOGGLE", "A"), action("TOGGLE", "A"), action("EXPAND", "B"), action("COLLAPSE", "B"),
               action("COLLAPSE", "C"), action("EXPAND", "C"), action("TOGGLE", "D"), action("TOGGLE", "E")]
    assert_equal(%w[D E], Wrangle::SkillRun.steps_from(actions, ["Configure"]).map { _1["label"] })
  end

  def test_inverse_actions_require_matching_target_keys_and_subroles
    toggle = action("TOGGLE", "Enabled").merge("target_key" => "one", "subrole" => "switch")
    [toggle.merge("target_key" => "two"), toggle.merge("subrole" => "box"), toggle.except("target_key")].each do |other|
      assert_equal 2, Wrangle::SkillRun.steps_from([toggle, other], ["Configure"]).size
    end
    assert_nil Wrangle::SkillRun.steps_from([toggle, toggle], ["Configure"])
  end

  def test_keys_and_navigation_survive_teaching_except_immediate_retries
    press = action("PRESS", "Next").merge("effect" => "unchanged", "before_revision" => "a", "after_revision" => "b")
    open = press.merge("operation" => "OPEN", "effect" => "unverified")
    keys = %w[KEY_RETURN KEY_ESCAPE].map { action(_1, "Name").merge("effect" => "unverified") }
    actions = [press, press, open, *keys, press.merge("after_revision" => "a"),
               keys.last.merge("dispatch" => "refused")]
    steps = Wrangle::SkillRun.steps_from(actions, ["Go"])
    assert_equal(%w[PRESS OPEN KEY_RETURN KEY_ESCAPE], steps.map { _1["operation"] })
  end

  def test_repeated_navigation_on_successive_pages_keeps_both_steps
    first = action("PRESS", "Next").merge("effect" => "unchanged", "before_revision" => "a", "after_revision" => "b")
    second = first.merge("before_revision" => "b", "after_revision" => "c")
    steps = Wrangle::SkillRun.steps_from([first, second], ["Go"])
    assert_equal(%w[PRESS PRESS], steps.map { _1["operation"] })
  end

  def test_steps_exclude_refusals_and_unconfirmed_presses_without_revisions
    actions = [action("PRESS", "Displays"), action("PRESS", "Nope").merge("dispatch" => "not_delivered"),
               action("PRESS", "Wrong").merge("effect" => "unverified"), action("PRESS", "Unknown").except("effect")]
    assert_equal [{ "leg" => 0, "operation" => "PRESS", "role" => "row", "label" => "Displays" }],
                 Wrangle::SkillRun.steps_from(actions, ["Open Displays"])
  end

  def test_typed_text_without_an_offered_source_makes_the_run_plan_only
    actions = [{ "operation" => "SET_TEXT", "role" => "textfield", "label" => "Name", "dispatch" => "delivered",
                 "leg" => 0, "effect" => "verified", "text" => { "source" => "planner" } }]
    assert_nil Wrangle::SkillRun.steps_from(actions, ["Name it"])
  end
end
