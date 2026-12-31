# frozen_string_literal: true

require "test_helper"

class MenuPhraseTest < Minitest::Test
  def check(request, app = "Notes", bundle = "com.apple.Notes")
    Wrangle::AgentGuard.new(front: [app, bundle], run: nil, spoken: request, asks: true).checked(request).first
  end

  def test_the_menu_and_item_must_be_app_commands
    ["Apple > About This Mac", "Notes > Services", "Services > Run", "Notes > Quit Notes", "File > Log Out…",
     "File > New > Note", "File > New Note then press Return"].each do |path|
      assert_raises(Wrangle::AgentGuard::Refused, path) { check("choose #{path}") }
    end
    [["Other", "com.apple.Terminal"], ["Rex", ""]].each do |app, bundle|
      refute_empty check("choose File > New Note", app, bundle).asks
    end
    [["Passwords", ""], ["Code", ""]].each do |app, bundle|
      assert_raises(Wrangle::AgentGuard::Refused) { check("choose File > New Note", app, bundle) }
      assert_raises(Wrangle::Instant::Never) { Wrangle::MenuPhrase.pin(["--front"], front: [app, bundle]) }
    end
    assert_raises(Wrangle::AgentGuard::Refused) { check("choose File > Open…", "Finder", "com.apple.finder") }
  end

  def test_plain_request_pins_the_front_app_instead_of_launching_another
    args = ["--front"]
    front = %w[Notes com.apple.Notes]
    Wrangle::MenuPhrase.pin(args, front:)
    assert_equal %w[--app Notes --require-front], args
    assert_raises(Wrangle::Instant::Never) { Wrangle::MenuPhrase.pin(%w[--app Finder], front:) }
    assert_raises(Wrangle::Instant::Never) { Wrangle::MenuPhrase.pin([], front:) }
  end

  def test_shortcut_is_allowed_in_notes_not_the_browser
    assert_empty check("press cmd+n").asks
    ["press cmd+n", "choose File > New Window", "choose File > New Tab",
     "choose History > Reopen Last Closed Window", "choose File > Open Location…"].each do |words|
      assert_raises(Wrangle::AgentGuard::Refused) { check(words, "Safari", "com.apple.Safari") }
    end
  end

  def test_a_menu_without_a_name_is_no_menu_command
    ["choose blue from the menu", "choose blue from a menu", "choose blue from the drop-down menu"].each do |words|
      assert_nil Wrangle::MenuPhrase.steps(words, alone: true), words
    end
    assert_equal [{ "action" => "choose", "menu" => "File", "says" => "New Note" }],
                 Wrangle::MenuPhrase.steps("choose New Note from the File menu", alone: true)
  end

  def test_an_ellipsis_does_not_hide_select_all
    ["Select All", "Select All…"].each do |item|
      run = Wrangle::AgentRun.new(said: "", pins: [%w[Notes com.apple.Notes]], asks: true)
      Wrangle::AgentGuard.new(front: %w[Notes com.apple.Notes], run:, spoken: "", asks: true)
                         .checked("choose Edit > #{item}")
      assert_equal "all", run.selected, item
    end
  end

  def test_risk_and_approval_checks_apply_even_when_the_user_named_it
    refute_empty check("choose Edit > Delete").asks
    refute_empty check("choose File > Share").asks
    refute_empty check("choose Tools > Accept", "Claude", "com.anthropic.claudefordesktop").asks
  end
end
