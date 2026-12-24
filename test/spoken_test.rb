# frozen_string_literal: true

require "test_helper"

# What Parakeet writes, and what `wrangle do` must be given. The cases of the Mac app's SpokenTests.swift, which
# these rules mirror, and what the Linux recognizer wrote in testing.
class SpokenTest < Minitest::Test
  HEARD = {
    "Hide Slack." => "Hide Slack",
    "Open Ghostty." => "Open Ghostty",
    "Open GitHub dot com." => "Open GitHub.com",
    "Open github.com." => "Open github.com",
    "Opengithub.com" => "Open github.com",
    "OpenGitHub.com." => "Open GitHub.com",
    "Hide Slack, then openexample.org." => "Hide Slack, then open example.org",
    "Open Openai.com" => "Open Openai.com",
    "Press Command-Shift-T." => "Press Command Shift T",
    "Press command shift T." => "Press command shift T",
    "Press Ctrl-Option-Space." => "Press Ctrl Option Space",
    "Open github dot com, then press command-L." => "Open github.com, then press command L",
    "Click Submit." => "Click Submit",
    "Double-click Save." => "Double click Save",
    "Right-click the File menu." => "Right click the File menu",
    "Open Safari. Then press Enter." => "Open Safari, Then press Enter",
    "Open Safari. Type hello." => "Open Safari, Type hello",
    "Click the Send button." => "click Send",
    "Type “Mr. Smith-Jones. Then go dot com”" => "Type “Mr. Smith-Jones. Then go dot com”",
    'Type "co-op. Click", then press Enter.' => 'Type "co-op. Click", then press Enter'
  }.freeze

  def test_the_mac_cases
    HEARD.each { |said, request| assert_equal request, Wrangle::Spoken.request(said), said }
  end

  def test_ordinary_text_is_left_alone
    ["Type Dear Ann. I am well.", "Type I stayed. And slept. Go home. Right now.", "Type a dot com bubble",
     "Type the shift-work rota", "Type “Hello” he said. And left. Go home.", "Type “a” or “b” now. And go."]
      .each do |text|
      assert_equal text, Wrangle::Spoken.spoken(text)
    end
  end

  def test_a_sentence_before_a_command_ends_in_a_comma
    { "Click Save. And go back. Go to the next tab. Right click File." =>
        "Click Save, And go back, Go to the next tab, Right click File",
      "Type “a”, then click “b”. And go back." => "Type “a”, then click “b”, And go back",
      "Type “a”, then click Save. And go back." => "Type “a”, then click Save, And go back",
      "Click “type”. And go back." => "Click “type”, And go back",
      "Type hi. Press Enter." => "Type hi, Press Enter", "Type hi. Hide Slack." => "Type hi, Hide Slack",
      "Type hi. Go to example.com." => "Type hi, Go to example.com" }
      .each { |said, request| assert_equal request, Wrangle::Spoken.request(said) }
  end

  def test_linux_spellings
    assert_equal "Open Ghostty", Wrangle::Spoken.request("Open Ghosty.")
    assert_equal "Press super shift T", Wrangle::Spoken.request("Press super-shift-T.")
    assert_equal 'Type "my ghosty story"', Wrangle::Spoken.request('Type "my ghosty story".')
    assert_equal "", Wrangle::Spoken.request("  \n")
  end
end
