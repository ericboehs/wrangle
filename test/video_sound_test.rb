# frozen_string_literal: true

require_relative "test_helper"
require "wrangle/instant"

class VideoSoundTest < Minitest::Test
  def test_player_only_phrases
    rules = Wrangle::Instant.new(here: true)
    ["mute", "mute it", "mute the video", "mute youtube", "unmute", "unmute it", "unmute the video"].each do |phrase|
      assert_equal [{ "action" => phrase.split.first }], rules.steps("Okay, could you #{phrase}, please?")
    end
    { "turn it up" => 20, "turn it down" => -20, "turn up the volume" => 20, "turn the volume down" => -20,
      "turn the video up" => 20, "louder" => 20, "quieter" => -20, "make it louder" => 20,
      "turn it up a bit" => 10, "turn it down a little" => -10, "turn it down a lot" => -40 }.each do |phrase, points|
      assert_equal [{ "action" => "volume", "points" => points }], rules.steps("Hey, #{phrase}, please.")
    end
  end

  def test_not_system_or_compound_commands
    rules = Wrangle::Instant.new(here: true)
    ["mute the call", "mute my mic", "mute zoom", "turn it off", "turn it around", "turn up the brightness",
     "turn down the lights", "mute then copy", "copy then turn it down"].each do |phrase|
      assert_raises(Wrangle::Instant::NotUnderstood, phrase) { rules.steps(phrase) }
    end
    assert_raises(Wrangle::Instant::NotUnderstood) { Wrangle::Instant.new(mac: true).steps("mute") }
  end
end
