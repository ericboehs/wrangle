# frozen_string_literal: true

require_relative "test_helper"
require "wrangle/instant"

class SeekPhraseTest < Minitest::Test
  def test_directions_and_durations
    rules = Wrangle::Instant.new(here: true, watch: -> { true })
    { "forward 45" => 45, "back 45" => -45,
      "skip forward 45 seconds" => 45, "skip ahead thirty seconds" => 30, "skip 10 seconds" => 10,
      "fast forward two minutes" => 120, "go forward a minute" => 60, "go back 10 seconds" => -10,
      "skip back thirty seconds" => -30, "rewind 15 seconds" => -15, "rewind a minute and a half" => -90,
      "skip ahead" => 10, "rewind" => -10, "skip forward forty-five seconds" => 45,
      "skip forty five seconds" => 45, "rewind six hundred seconds" => -600,
      "skip one hundred and twenty seconds" => 120 }.each do |phrase, seconds|
      assert_equal [{ "action" => "seek", "seconds" => seconds }], rules.steps("Okay, could you #{phrase}, please?")
    end
    assert_equal(%w[seek pause], rules.steps("rewind a minute and a half then pause the video").map { _1["action"] })
    assert_equal "rewind a minute and a half", rules.steps("type rewind a minute and a half").first["text"]
  end

  def test_absolute_video_time
    rules = Wrangle::Instant.new(here: true, front: "Safari", watch: -> { true })
    { "go to 2:30" => 150, "skip to 2 30" => 150, "jump to 2.30" => 150, "skip to two thirty" => 150,
      "jump to 1:02:03" => 3723, "skip to two minutes thirty" => 150, "go to minute five" => 300,
      "skip to the 10 minute mark" => 600, "start from the beginning" => 0, "start over" => 0 }.each do |phrase, at|
      assert_equal [{ "action" => "seek", "at" => at }], rules.steps("Okay, could you #{phrase}, please?")
    end
    assert_equal [{ "action" => "seek", "at" => 0, "play" => true }], rules.steps("play it from the beginning")
    ["go to the beginning", "go to 2nd tab", "skip to the next song", "go to page 2", "go to 2:60",
     "2:30", "skip to 2:30 then pause the video", "skip to two thirty seconds"].each do |phrase|
      refute rules.steps(phrase).any? { _1["action"] == "seek" }, phrase
    rescue Wrangle::Instant::NotUnderstood
      next
    end
  end

  def test_away_from_a_watch_page
    rules = Wrangle::Instant.new(here: true, front: "Safari", watch: -> { false })
    ["start over", "start from the beginning", "go to 10 30", "go back 2 minutes", "skip 30 seconds"].each do |phrase|
      refute rules.steps(phrase).any? { _1["action"] == "seek" }, phrase
    rescue Wrangle::Instant::NotUnderstood
      next
    end
    ["restart the video", "go to the beginning of the video", "start YouTube from the beginning"].each do |phrase|
      assert_equal [{ "action" => "seek", "app" => "YouTube", "at" => 0 }], rules.steps(phrase)
    end
    assert_equal [{ "action" => "seek", "app" => "YouTube", "seconds" => 30 }],
                 rules.steps("skip 30 seconds on YouTube")
    assert_equal [{ "action" => "seek", "app" => "YouTube", "at" => 150 }], rules.steps("skip the video to 2:30")
  end

  def test_only_whole_local_time_requests
    assert_equal "key", Wrangle::Instant.new(here: true).steps("go back").first["action"]
    ["skip the ad", "skip this song", "go back a tab", "skip to 230", "go back two pages", "skip",
     "rewind 0 seconds", "skip 601 seconds", "skip 10 minutes then rewind", "go forward 11 minutes"].each do |phrase|
      assert_raises(Wrangle::Instant::NotUnderstood, phrase) { Wrangle::Instant.new(here: true).steps(phrase) }
    end
    assert_raises(Wrangle::Instant::NotUnderstood) { Wrangle::Instant.new(mac: true).steps("rewind") }
    assert_raises(Wrangle::Instant::NotUnderstood) { Wrangle::Instant.new(here: true, linux: true).steps("rewind") }
  end
end
