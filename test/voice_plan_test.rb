# frozen_string_literal: true

require "test_helper"

# What the voice panel shows before a plain request runs, and what asks first: the Mac app's rules (Voice.swift).
class VoicePlanTest < Minitest::Test
  def plan(steps) = Wrangle::VoicePlan.new(request: "r", batch: JSON.generate(steps), app: "Ghostty")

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

  def test_what_asks_first
    risky = [{ action: "click", says: "Delete" }, { action: "click", says: "Sign out" },
             { action: "click", says: "Empty Trash" }, { action: "key", key: "super+q" },
             { action: "key", key: "super+BackSpace" }, { action: "key", key: "ctrl+q" },
             { action: "key", key: "alt+F4" }, { action: "key", key: "super+w" },
             { action: "key", key: "super+shift+q" },
             # Linux: the desktop takes Super chords (a terminal, another workspace); Delete trashes files.
             { action: "key", key: "super+Return" }, { action: "key", key: "super+1" },
             { action: "key", key: "Delete" }, { action: "key", key: "shift+Delete" }]
    risky.each { assert plan([{ action: "key", key: "ctrl+t" }, _1]).risky?, _1.inspect }

    safe = [{ action: "click", says: "Save" }, { action: "click", says: "Sender" }, { action: "key", key: "ctrl+w" },
            { action: "key", key: "q" }, { action: "type", text: "delete everything" },
            { action: "open", url: "pay.com" },
            # Asked for in so many words, and the app itself asks about unsaved work.
            { action: "close" }]
    safe.each { refute plan([_1]).risky?, _1.inspect }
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
