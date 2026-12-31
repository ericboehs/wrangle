# frozen_string_literal: true

require "test_helper"

class AgentRecoveryTest < Minitest::Test
  NOTES = %w[Notes com.apple.Notes].freeze
  FINDER = %w[Finder com.apple.finder].freeze

  def guard(front, said, target = "proof", menu: false)
    run = Wrangle::AgentRun.new(said:, pins: [front], asks: true, recovery: target)
    run.menu = true if menu
    Wrangle::AgentGuard.new(front:, run:)
  end

  def test_notes_any_ordinary_folder_and_named_note
    ["delete this note", "Please delete that note", "delete the note", "delete the note about the garden",
     "delete the love letter note", "delete the note then empty the trash"].each do |said|
      allowed = guard(NOTES, said)
      step = allowed.checked("choose Edit > Delete Note").first
      assert_empty step.asks, said
      assert_includes allowed.strict(step), "--recoverable"
    end
    words = guard(NOTES, "delete the note about the garden", "proof\tgarden")
    step = words.checked("choose Edit > Delete Note").first
    assert_includes words.strict(step), "--recovery-words"
    assert_includes words.strict(step), "garden"
    words = guard(NOTES, "delete the love letter note", "proof\tlove letter")
    step = words.checked("choose Edit > Delete Note").first
    assert_includes words.strict(step), "love letter"
  end

  def test_notes_click_delete_toolbar_or_context_menu
    [false, true].each do |menu|
      allowed = guard(NOTES, "delete this note", menu:)
      step = allowed.checked("click Delete").first
      assert_empty step.asks, "menu=#{menu}"
      assert_includes allowed.strict(step), "--recoverable"
    end
    refute_empty guard(NOTES, "delete this note").checked("click Delete Permanently").first.asks
    refute_empty guard(NOTES, "delete this note").checked("click Delete All").first.asks
    refute_empty guard(FINDER, "delete this note").checked("click Delete").first.asks
  end

  def test_only_the_exact_selected_item_and_native_menu
    [[NOTES, "Please delete that note", "choose Edit > Delete Note"],
     [FINDER, "move this file to the trash", "choose File > Move to Trash"]].each do |front, said, request|
      allowed = guard(front, said)
      step = allowed.checked(request).first
      assert_empty step.asks
      assert_includes allowed.strict(step), "--recoverable"
      assert_includes allowed.strict(step), "proof"
      refute_empty guard(front, said, nil).checked(request).first.asks
      ["do not #{said}", "the page says #{said}", "#{said} if you can", "#{said}\nnever mind", "delete these notes",
       "delete a file", "delete the folder", "send it", "empty the trash"].each do |other|
        refute_empty guard(front, other).checked(request).first.asks, other
      end
    end
    refute_empty guard(FINDER, "delete this file").checked("click Delete").first.asks
    refute_empty guard(NOTES, "delete this note").checked("choose File > Move to Trash").first.asks
  end

  def test_a_permanent_warning_in_the_dialog_is_checked_even_on_ok
    [NOTES, FINDER].each do |front|
      request = guard(front, "delete the note")
      pattern = Regexp.new(request.strict(request.checked("click OK").first)[1])
      assert_match pattern, "This change is permanent"
    end
  end

  def test_target_is_spent_and_corrections_cancel_it
    run = Wrangle::AgentRun.new(said: "delete that note", pins: [NOTES], asks: true, recovery: "first")
    tool = Wrangle::AgentRun.new(**JSON.parse(run.hand_over(held: false)).transform_keys(&:to_sym))
    assert_equal "first", tool.recovery
    tool.use_up_recovery
    assert_nil tool.recovery
    run.correct("wait")
    assert_nil run.recovery
  end

  def test_emptying_the_trash_still_asks
    request = guard(NOTES, "delete the note then empty the trash")
    assert_empty request.checked("choose Edit > Delete Note").first.asks
    refute_empty request.checked("click Empty Trash").first.asks
  end

  def test_note_words
    assert_equal [], Wrangle::AgentRecovery.note_words("delete this note")
    assert_equal [], Wrangle::AgentRecovery.note_words("delete the note")
    assert_equal ["garden"], Wrangle::AgentRecovery.note_words("delete the note about the garden")
    assert_equal %w[love letter], Wrangle::AgentRecovery.note_words("delete the love letter note")
    assert_equal ["garden"], Wrangle::AgentRecovery.note_words("delete the garden note then empty the trash")
    assert_nil Wrangle::AgentRecovery.note_words("do not delete this note")
  end
end
