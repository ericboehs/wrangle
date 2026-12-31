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

  def test_capture_returns_token_and_note_words_for_the_matching_app
    token = "a" * 64
    Dir.mktmpdir do |dir|
      log = File.join(dir, "args")
      script = File.join(dir, "vnc")
      File.write(script, <<~SH)
        #!/bin/sh
        printf '%s\n' "$*" >> "#{log}"
        printf '%s' "#{token}"
      SH
      File.chmod(0o755, script)
      with_vnc_binary(script) do
        assert_equal token, Wrangle::AgentRecovery.capture(NOTES, "delete this note")
        assert_equal token, Wrangle::AgentRecovery.capture(FINDER, "move this file to the trash")
        assert_equal "#{token}\tgarden",
                     Wrangle::AgentRecovery.capture(NOTES, "delete the note about the garden")
        assert_nil Wrangle::AgentRecovery.capture(NOTES, "open the note")
      end
      assert_equal ["this-mac --recovery-target", "this-mac --recovery-target",
                    "this-mac --recovery-target garden"], File.readlines(log, chomp: true)
    end
  end

  def test_capture_refuses_a_failed_or_bad_token_and_missing_tool
    Dir.mktmpdir do |dir|
      bad_token = File.join(dir, "bad_token")
      File.write(bad_token, "#!/bin/sh\nprintf '%s' 'not-a-token'\n")
      File.chmod(0o755, bad_token)
      with_vnc_binary(bad_token) do
        assert_nil Wrangle::AgentRecovery.capture(NOTES, "delete this note")
      end
      failed = File.join(dir, "failed")
      File.write(failed, "#!/bin/sh\nprintf '%s' '#{"b" * 64}'\nexit 1\n")
      File.chmod(0o755, failed)
      with_vnc_binary(failed) do
        assert_nil Wrangle::AgentRecovery.capture(NOTES, "delete this note")
      end
      with_vnc_binary(File.join(dir, "missing")) do
        assert_nil Wrangle::AgentRecovery.capture(NOTES, "delete this note")
      end
    end
    assert_nil Wrangle::AgentRecovery.path("com.apple.safari", "delete this note")
  end

  def test_recovery_requires_the_same_words_spoken_now
    run = Wrangle::AgentRun.new(said: "delete this note", pins: [NOTES], asks: true, recovery: "proof")
    guard = Wrangle::AgentGuard.new(front: NOTES, run: run, spoken: "delete that note")
    step = guard.checked("choose Edit > Delete Note").first
    refute_empty step.asks
    refute_includes guard.strict(step), "--recoverable"
  end

  def test_notes_recovery_does_not_cover_other_actions
    allowed = guard(NOTES, "delete this note")
    step = allowed.checked("type hello").first
    refute_includes allowed.strict(step), "--recoverable"
  end

  def test_recovery_without_a_run_never_offers_the_exception
    guard = Wrangle::AgentGuard.new(front: NOTES, run: nil, asks: true)
    step = guard.checked("choose Edit > Delete Note").first
    refute_empty step.asks
    refute_includes guard.strict(step), "--recoverable"
  end

  def with_vnc_binary(path)
    original = Wrangle::VncTool.method(:binary)
    Wrangle::VncTool.define_singleton_method(:binary) { |**| path }
    yield
  ensure
    Wrangle::VncTool.define_singleton_method(:binary, original)
  end
end
