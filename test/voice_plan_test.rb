# frozen_string_literal: true

require "test_helper"

# What the voice panel shows before a plain request runs, and what asks first: the Mac app's rules (Voice.swift).
class VoicePlanTest < Minitest::Test
  def plan(steps) = Wrangle::VoicePlan.new(request: "r", batch: JSON.generate(steps), app: "Ghostty")

  def close_asks?(window, *before)
    Wrangle::VoicePlan.new(request: "r", batch: JSON.generate([*before, { action: "close" }]), app: "A", window:).risky?
  end

  def test_steps_in_words
    words = plan([{ action: "click", says: "Save", count: 2 }, { action: "click", says: "File", button: "right" },
                  { action: "key", key: "ctrl+shift+Page_Down" }, { action: "type", text: "hi\nthere" },
                  { action: "wheel", to: "top" }, { action: "wheel", to: "down" },
                  { action: "open", url: "github.com" }, { action: "open", app: "Ghostty" },
                  { action: "hide", app: "Slack" }, { action: "close" }]).summary

    assert_equal ["Double-click “Save”", "Right-click “File”", "Press Ctrl-Shift-Page Down", "Type “hi⏎there”",
                  "Scroll to the top", "Scroll down", "Open github.com", "Open Ghostty", "Hide Slack",
                  "Close the window"],
                 words.split("\n")
  end

  # The same words as in the Mac app, and each can be said back.
  def test_scroll_amounts_in_words
    found = plan([0.2, 0.5, 1, 2].map { { action: "wheel", to: "down", by: _1 } })
    assert_equal ["Scroll down a little", "Scroll down half a page", "Scroll down one page", "Scroll down 2 pages"],
                 found.summary.split("\n")
    refute found.risky?
    assert_equal found.steps, Wrangle::Instant.new(here: true).steps(found.summary.tr("\n", ","))
  end

  def test_what_asks_first
    risky = [{ action: "click", says: "Delete" }, { action: "click", says: "Sign out" },
             { action: "click", says: "Empty Trash" }, { action: "click", says: "Cancel subscription" },
             { action: "click", says: "Cancel Disney+ subscription" }, { action: "click", says: "Cancel\u00a0plan" },
             { action: "key", key: "super+q" },
             { action: "key", key: "super+BackSpace" }, { action: "key", key: "ctrl+q" },
             { action: "key", key: "alt+F4" }, { action: "key", key: "super+w" },
             { action: "key", key: "super+shift+q" },
             # Linux: the desktop takes Super chords (a terminal, another workspace); Delete trashes files.
             { action: "key", key: "super+Return" }, { action: "key", key: "super+1" },
             { action: "key", key: "Delete" }, { action: "key", key: "shift+Delete" }]
    risky.each { assert plan([{ action: "key", key: "ctrl+t" }, _1]).risky?, _1.inspect }

    safe = [{ action: "click", says: "Save" }, { action: "click", says: "Cancel" },
            { action: "click", says: "Sender" }, { action: "key", key: "ctrl+w" },
            { action: "key", key: "q" }, { action: "type", text: "delete everything" },
            { action: "open", url: "pay.com" }]
    safe.each { refute plan([_1]).risky?, _1.inspect }
  end

  # A terminal may close without asking, whatever runs in it, and dictated text can end in "and close the window".
  def test_closing_the_window_asks_unless_it_is_all_that_was_asked_for_and_no_terminal
    %w[foot footclient com.mitchellh.ghostty kitty Alacritty org.wezfurlong.wezterm org.kde.konsole XTerm st
       gnome-terminal-server org.gnome.Console org.gnome.Ptyxis org.omarchy.btop TUI.float].each do |name|
      assert close_asks?({ "class" => name }), name
    end
    assert close_asks?({ "class" => "mine", "initialClass" => "foot" })
    [{}, { "class" => "" }, { "class" => nil }].each { assert close_asks?(_1), "no class: it may be a terminal" }

    %w[chromium org.gnome.Nautilus Slack steam libreoffice-writer].each do |name|
      refute close_asks?({ "class" => name }), name
      assert close_asks?({ "class" => name }, { action: "type", text: "I went home" }), "#{name}, after another step"
    end
  end

  def test_report_and_what_reads_the_screen
    found = plan([{ action: "key", key: "ctrl+t" }, { action: "click", says: "Save" }])
    assert_equal "✓ Press Ctrl-T\nClick “Save”",
                 found.report("step 1 key \"ctrl+t\" ok\nstep 2 click \"Save\" ok at 3,4")
    assert_equal "step 1 scroll down ok, but nothing moved", found.report("step 1 scroll down ok, but nothing moved")
    assert found.looks?
    refute plan([{ action: "key", key: "ctrl+t" }]).looks?
  end

  def test_a_preview_that_is_not_steps
    assert_raises(ArgumentError) { Wrangle::VoicePlan.new(request: "r", batch: "nope", app: "A") }
    assert_raises(ArgumentError) { Wrangle::VoicePlan.new(request: "r", batch: "[]", app: "A") }
    assert_raises(ArgumentError) { Wrangle::VoicePlan.new(request: "r", batch: '[{"action":"key"}]', app: "") }
  end
end
