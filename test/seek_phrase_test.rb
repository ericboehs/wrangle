# frozen_string_literal: true

require_relative "test_helper"
require "wrangle/instant"

class SeekPhraseTest < Minitest::Test
  def test_directions_and_durations
    rules = Wrangle::Instant.new(here: true)
    { "skip forward 45 seconds" => 45, "skip ahead thirty seconds" => 30, "skip 10 seconds" => 10,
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

  def test_only_whole_local_time_requests
    assert_equal "key", Wrangle::Instant.new(here: true).steps("go back").first["action"]
    ["skip the ad", "skip this song", "go back a tab", "skip to 2:30", "go back two pages", "skip",
     "rewind 0 seconds", "skip 601 seconds", "skip 10 minutes then rewind", "go forward 11 minutes"].each do |phrase|
      assert_raises(Wrangle::Instant::NotUnderstood, phrase) { Wrangle::Instant.new(here: true).steps(phrase) }
    end
    assert_raises(Wrangle::Instant::NotUnderstood) { Wrangle::Instant.new(mac: true).steps("rewind") }
    assert_raises(Wrangle::Instant::NotUnderstood) { Wrangle::Instant.new(here: true, linux: true).steps("rewind") }
  end
end
