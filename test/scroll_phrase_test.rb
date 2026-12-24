# frozen_string_literal: true

require "test_helper"

# "Scroll up just a little bit." runs without a model, by a share of the window.
class ScrollPhraseTest < Minitest::Test
  def here(request) = Wrangle::Instant.new(here: true).steps(request).map { _1.values_at("to", "by").compact }

  def test_amounts
    {
      ["up"] => ["Scroll up", "scroll up more", "scroll up further", "scroll back up", "just scroll up", "page up",
                 "scroll the page up", "scroll up again"],
      ["up", 0.2] => ["Scroll up just a little bit.", "scroll up a little", "scroll up just a little",
                      "scroll up slightly", "scroll up a bit more", "scroll up a bit", "slightly scroll up",
                      "scroll a little up", "scroll up a tiny bit", "Can you scroll up a little bit, please?",
                      "Scroll up, just a little bit.", "Scroll up. Just a little.", "scroll up a little further"],
      ["down", 2] => ["scroll down a lot", "scroll way down", "scroll down way more", "scroll down two pages",
                      "scroll down 2 screens", "scroll down a lot more", "scroll down by two pages", "scroll far down"],
      ["down", 0.5] => ["scroll down half a page", "scroll down by half a screen", "scroll half a page down",
                        "scroll down another half page"],
      ["down", 1] => ["scroll down one page", "scroll down a page", "scroll down another page",
                      "scroll down one more page", "scroll down a full page"],
      ["down", 3] => ["scroll down three pages", "scroll down a few pages"],
      ["top"] => ["scroll to top", "scroll to the top", "scroll back up to the top", "scroll all the way up"],
      ["bottom"] => ["scroll to bottom", "scroll to the end", "scroll to the bottom of the page",
                     "scroll down all the way"]
    }.each { |step, requests| requests.each { assert_equal [step], here(_1), _1 } }
  end

  def test_with_other_steps
    assert_equal [["down", 0.2], ["up", 2]], here("scroll down, a little, then scroll up a lot")
    typed = Wrangle::Instant.new(here: true).steps('type "scroll up, a little"')
    assert_equal "scroll up, a little", typed.first["text"]
  end

  def test_anything_else_is_left_to_the_agent
    ["scroll", "scroll down to the comments", "scroll down 50 pages", "scroll down zero pages", "keep scrolling",
     "scroll down until you see Save", "scroll down a little a lot", "scroll down the second page",
     "scroll down 0 pages"].each do |request|
      assert_raises(Wrangle::Instant::NotUnderstood, request) { here(request) }
    end
  end

  # A guest gets Page Down, which knows no amounts.
  def test_a_guest_takes_only_whole_scrolls
    guest = ->(request) { Wrangle::Instant.new.steps(request).map { _1["key"] } }
    assert_equal ["Page_Down"], guest.call("scroll down")
    assert_equal ["ctrl+Home"], guest.call("scroll to the top")
    assert_raises(Wrangle::Instant::NotUnderstood) { guest.call("scroll down a little") }
  end
end
