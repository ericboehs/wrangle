# frozen_string_literal: true

require "test_helper"

# Finding a name among the lines read off a window, as VNCSays does on the Mac.
class TextMatchTest < Minitest::Test
  def line(text, x = 0, y = 0, w = 100) = { "text" => text, "x" => x, "y" => y, "w" => w, "h" => 20 }

  def test_a_whole_line_beats_the_same_words_inside_a_longer_one
    verdict, found = Wrangle::TextMatch.choose("save", [line("Save As", 0, 0), line("Save", 0, 40)])

    assert_equal :found, verdict
    assert_equal [40, true], found.values_at("y", "exact")
  end

  def test_words_inside_a_line_get_their_share_of_it
    verdict, found = Wrangle::TextMatch.choose("as", [line("Save As", 0, 0, 70)])

    assert_equal :found, verdict
    assert_equal [50, 20, false], found.values_at("x", "w", "exact")
  end

  def test_the_readers_own_word_boxes_beat_a_share_of_the_letters
    words = [{ "text" => "File", "x" => 0, "y" => 2, "w" => 30, "h" => 18 },
             { "text" => "Preferences", "x" => 200, "y" => 1, "w" => 90, "h" => 19 }]
    both = line("File Preferences", 0, 0, 300).merge("words" => words)
    verdict, found = Wrangle::TextMatch.choose("preferences", [both])

    assert_equal :found, verdict
    assert_equal [200, 1, 90, 19], found.values_at("x", "y", "w", "h")
  end

  def test_a_trailing_ellipsis_does_not_count_and_whole_words_only
    assert_equal :found, Wrangle::TextMatch.choose("Save as", [line("Save  As…")]).first
    assert_equal :found, Wrangle::TextMatch.choose("Open...", [line("Open")]).first
    assert_equal :found, Wrangle::TextMatch.choose("print", [line("Print... Ctrl+P")]).first
    assert_equal [:none], Wrangle::TextMatch.choose("save", [line("Saved"), line("Unsave it")])
    assert_equal [:none], Wrangle::TextMatch.choose("  ", [line("Save")])
  end

  def test_a_name_that_is_there_twice_is_never_guessed
    verdict, found = Wrangle::TextMatch.choose("Twin", [line("Twin", 0, 0), line("Twin", 0, 50)])

    assert_equal :twice, verdict
    assert_equal([0, 50], found.map { _1["y"] })
    assert_equal :twice, Wrangle::TextMatch.choose("ok", [line("ok then"), line("not ok")]).first
  end
end
