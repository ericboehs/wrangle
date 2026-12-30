# frozen_string_literal: true

require_relative "test_helper"
require "tmpdir"
require "wrangle/instant"
require "wrangle/agent_models"

class SpokenCommandsTest < Minitest::Test
  def plan(words, front: "Notes")
    Wrangle::Instant.new(here: true, front:).steps(words, by_sound: true)
  end

  def test_control_requires_a_literal_digit_and_terminals_only_accept_command
    %w[for to too won ate].each do |word|
      assert_raises(Wrangle::Instant::NotUnderstood) { plan("control #{word}") }
    end
    ["control 4", "option five", "option won"].each do |words|
      assert_raises(Wrangle::Instant::NotUnderstood) { plan(words, front: "Terminal") }
    end
    assert_equal "super+3", plan("command three", front: "Terminal").first.fetch("key")
  end

  def test_single_modifier_digit
    { "Command won" => "super+1", "okay, command too." => "super+2", "Control four" => "ctrl+4",
      "Control 2" => "ctrl+2", "Alright option ate" => "alt+8", "command 0" => "super+0",
      "option nine" => "alt+9", "OK, command 1." => "super+1" }.each do |words, key|
      assert_equal [{ "action" => "key", "key" => key, "wait" => 0.2 }], plan(words)
    end
    ["command line", "command too much", "he said command one", "command ten", "command one then scroll down",
     "command uh two", "command one please", "command shift for", "command one, no two"].each do |words|
      assert_raises(Wrangle::Instant::NotUnderstood, words) { plan(words) }
    end
  end

  def test_local_opening_policy_is_independent_of_model_selection
    %w[apps sites words unknown_site].each do |key|
      agent = { "unknown_site" => "test/local" }
      agent["rules"] = [{ key => ["garden.example"], "model" => "test/private" }] unless key == "unknown_site"
      voice = -> { Wrangle::AgentModels.new("agent" => agent) }
      rules = Wrangle::Instant.new(here: true, front: "Editor", voice:)
      rules.steps("open Glim", by_sound: true)
      assert_equal({ links: {}, pages: Wrangle::SpokenCommands::PAGES }, rules.pause_rules, key)
    end
  end

  def test_pause_policy_fails_closed_for_invalid_config
    invalid = -> { Wrangle::AgentModels.new("agent" => false) }
    [invalid, -> { raise Wrangle::DriverError, "unavailable" }].each do |voice|
      rules = Wrangle::Instant.new(here: true, front: "Editor", voice:)
      rules.steps("open Glim", by_sound: true)
      assert_nil rules.pause_rules
    end
  end

  def test_only_single_names_are_opened_as_one_app
    ["open", "go to", "switch to"].each do |verb|
      assert_equal [{ "action" => "open", "app" => "Glim Pet" }], plan("#{verb} Glim Pet")
      assert_raises(Wrangle::Instant::NotUnderstood) { plan("#{verb} Atlas and explain this") }
    end
    assert_equal(%w[open wheel], plan("open Glim and scroll down").map { _1["action"] })
  end

  def test_a_corrected_opening_opens_the_last_name
    ["open", "go to", "switch to"].each do |verb|
      ["Atlas, no, open Glim", "Atlas, no, go to Glim", "Atlas, no, Glim", "Atlas no Glim",
       "Atlas. No, open Glim", "Atlas. No. Open Glim"].each do |words|
        assert_equal [{ "action" => "open", "app" => "Glim" }], plan("#{verb} #{words}"), "#{verb} #{words}"
      end
      ["Atlas, no, stop", "Atlas, no, open it", "Atlas, no, close Glim", "Atlas, no, don't"].each do |words|
        assert_raises(Wrangle::Instant::NotUnderstood, words) { plan("#{verb} #{words}") }
      end
    end
  end

  def test_click_corrections_never_join_two_names
    ["Click Next. No, Back.", "click Next no Back", "click Next, no, wait", "click Next, no, Back then click Pine",
     "click Pine! Stop", "click Pine? Actually Oak", "click Pine, sorry",
     "open Glim and click Pine. No, Back", "click Pine no, Back"].each do |words|
      assert_raises(Wrangle::Instant::NotUnderstood, words) { plan(words) }
    end
    ["No", "No thanks", "Yes or No"].each do |name|
      assert_equal name, plan("click #{name}").first["says"]
      assert_equal name, plan("click on #{name}").first["says"]
    end
  end

  def test_only_the_final_plain_command_runs
    assert_equal plan("click Back"), plan("click Next, no, Back")
    assert_equal plan("click Back"), plan("click Next, no, click Back.")
    assert_equal plan("scroll up"), plan("scroll down, no, up")
    assert_equal plan("scroll down"), plan("scroll up, no, scroll down.")
  end

  def test_taking_a_click_back_names_no_other_control
    %w[thanks nothing none forget hold okay nevermind undo].each do |word|
      ["click Next, no, #{word}", "click Next, no, #{word}."].each do |words|
        assert_raises(Wrangle::Instant::NotUnderstood, words) { plan(words) }
      end
    end
  end

  def test_no_after_a_second_step_is_no_correction
    assert_equal(%w[open click], plan("open Glim and click No").map { _1["action"] })
    assert_equal(%w[open click], plan("open Glim and click No thanks").map { _1["action"] })
    assert_equal(%w[open type], plan("open Glim and type no problem").map { _1["action"] })
  end

  def test_named_positions
    assert_equal [{ "action" => "open", "app" => "Left Bank" }, { "action" => "place", "to" => "left-half" }],
                 plan("Okay, now put the Left Bank app on the left side of the screen?")
    assert_equal "Right Settings", plan("Move Right Settings to the top right corner").first["app"]
    assert_equal "Nimbus", plan("Put the Nimbus terminal on the right").first["app"]
    pair = plan("open Notes on the left and Safari on the right")
    assert_equal(%w[Notes left-half Safari right-half], pair.map { _1["app"] || _1["to"] })
    assert_equal pair, plan("put Notes and Safari side by side")
    assert_equal pair, plan("Notes on the left and Safari on the right")
    assert_equal pair, plan("Notes left, Safari right")
    assert_equal pair, plan("Open Notes and Safari side by side")
    assert_equal pair.take(2), plan("Open Notes to the left")
  end

  def test_mac_checks_names_before_placement
    assert_equal "Imaginary", plan("put the Imaginary app on the right").first["app"]
    assert_equal "Imaginary", plan("put Nimbus and Imaginary side by side")[2]["app"]
    assert_equal [{ "action" => "place", "to" => "left-half" }], plan("put this window on the left")
  end

  def test_arrow_keys_are_not_a_layout
    assert_equal(%w[Left Right], plan("press left, press right").map { _1["key"] })
    assert_equal(%w[Left Right], plan("hit left, hit right").map { _1["key"] })
  end

  def test_button_is_not_a_joined_placement_verb
    assert_raises(Wrangle::Instant::NotUnderstood) { plan("button on the left") }
  end

  def test_placement_keeps_the_heard_name
    assert_equal "lock bin", plan("Hoodlock bin on the right").first["app"]
    assert_equal "lim pet", plan("Hoodlim pet on the left").first["app"]
    assert_equal "Glim pet", plan("Put the Glim pet on the right").first["app"]
    ["Hoodlim pet on the left side", "Hoodlim pet on the left and type hi", "tell GlimPad on the right",
     "the file on the right", "put the file on the left"].each do |words|
      assert_raises(Wrangle::Instant::NotUnderstood, words) { plan(words) }
    end
  end

  def test_undo_only_when_there_is_a_layout
    input = ENV.delete("WRANGLE_VOICE_INPUT")
    original = ENV.fetch("WRANGLE_HOME", nil)
    Dir.mktmpdir do |home|
      ENV["WRANGLE_HOME"] = home
      assert_equal "super+z", plan("undo").first["key"]
      path = File.join(home, "window-undo.json")
      File.write(path, "{}")
      ["undo", "undo that", "put them back", "put it back", "restore"].each do |words|
        assert_equal [{ "action" => "undo-placement" }], plan(words)
      end
      File.rename(path, "#{path}.done")
      assert_raises(Wrangle::SpokenCommands::Invalid) { plan("undo") }
      File.rename("#{path}.done", path)
      ENV["WRANGLE_VOICE_INPUT"] = (Time.now.to_f + 1).to_s
      assert_equal "super+z", plan("undo").first["key"]
      assert_equal "undo-placement", plan("put it back").first["action"]
      ENV.delete("WRANGLE_VOICE_INPUT")
      File.utime(Time.now, Time.now - 31, path)
      assert_equal "super+z", plan("undo that").first["key"]
      assert_equal "restore", plan("restore").first["to"]
      assert_equal "undo-placement", plan("put them back").first["action"]
    end
  ensure
    ENV["WRANGLE_HOME"] = original
    ENV["WRANGLE_VOICE_INPUT"] = input
  end

  def test_destinations
    assert_equal "https://example.com", plan("Can you open example.com?").first["url"]
    assert_equal "https://example.com", plan("open example dot com").first["url"]
    assert_equal "Nimbus", plan("Okay, go to the Nimbus app").first["app"]
    assert_equal "Settings", plan("open Settings").first["app"]
    assert_equal "Settings Studio", plan("open Settings Studio").first["app"]
    ["display", "Bluetooth", "the sound", "Wi-Fi"].each do |name|
      assert_equal "settings", plan("can you open #{name} settings?").first["action"]
    end
    assert_equal "billing settings", plan("go to billing settings").first["app"]
  end

  def test_system_pages
    ["wifi", "bluetooth", "network", "VPN", "battery", "general", "about", "software update", "storage",
     "accessibility", "appearance", "control center", "menu bar", "desktop and dock", "the dock", "monitor",
     "screen saver", "wallpaper", "notifications", "focus", "screen time", "lock screen", "privacy & security",
     "screen recording", "privacy accessibility", "microphone", "Touch ID and Password", "users and groups",
     "internet accounts", "keyboard", "mouse", "trackpad", "printers and scanners", "date and time",
     "language and region", "login items", "sharing", "time machine"].each do |name|
      assert_equal "settings", plan("open #{name} settings").first["action"], name
    end
    assert_equal "accessibility", plan("open accessibility settings").first["to"]
    assert_equal "accessibilityPrivacy", plan("open accessibility privacy settings").first["to"]
  end

  def test_links
    links = { "my atlas" => "https://example.org/me" }
    rules = Wrangle::Instant.new(here: true, voice: -> { Wrangle::AgentModels.new("links" => links) })
    ["open Atlas, my Atlas.com.", "go to my Atlas", "open my Atlas dot com", "open Atlas, myatlas.com."].each do |words|
      assert_equal links.values.first, rules.steps(words, by_sound: true).first["url"]
    end
    assert_equal links, Wrangle::AgentModels.new("links" => links).links
    [nil, [], { "bad" => "http://example.org" }, { "bad" => "https://a@example.org" },
     { "bad" => "https://example.org\n" }, { "bad" => "https://" }].each do |bad|
      assert_raises(Wrangle::DriverError) { Wrangle::AgentModels.new("links" => bad) }
    end
  end

  def test_bad_links_do_not_break_opening
    rules = Wrangle::Instant.new(here: true, voice: -> { Wrangle::AgentModels.new("links" => []) })
    assert_equal "Notes", rules.steps("open Notes", by_sound: true).first["app"]
    assert_match(/voice.json/, rules.voice_warning)
  end

  def test_spoken_app_spellings_only_apply_to_an_explicit_app_command
    config = Wrangle::AgentModels.new("app_aliases" => { "nimbis" => "Nimbus" })
    rules = Wrangle::Instant.new(here: true, voice: -> { config })
    ["go to Nimbis", "put the Nimbis terminal on the right"].each do |words|
      assert_equal "Nimbus", rules.steps(words, by_sound: true).first["app"]
    end
    assert_equal "Nimbis", rules.steps("open Nimbis").first["app"]
    assert_equal "Nimbis", rules.steps("type Nimbis", by_sound: true).first["text"]
    assert_raises(Wrangle::DriverError) { Wrangle::AgentModels.new("app_aliases" => { "a" => "file:///bad" }) }
  end

  def test_search
    ["Can you Google cats & dogs?", "search Google for cats & dogs", "search cats & dogs on Google",
     "search the web for cats & dogs"].each do |words|
      assert_equal "https://www.google.com/search?q=cats+%26+dogs", plan(words).first["url"]
    end
    assert_equal "Safari", plan("Google cats in Safari").first["app"]
    assert_equal "Safari", plan("Google cats", front: "Safari").first["app"]
    assert_nil plan("Google cats", front: "Terminal").first["app"]
  end

  def test_not_commands
    ["Google it", "Google this", "Google that", "Google this error", "search for that", "search Google for this",
     "search for cats in Notes", "search this page for cats", "Google cats and tell me",
     "Google cats and write it in Notes", "search Google for cats then open Notes", "Google is a company",
     "he told me to put Notes on the left", "how do I open display settings?", "never Google that",
     "don't put Notes on the right", "put Notes on", "put Notes on the right and type hello",
     "put Notes on the right tomorrow", "did you Google cats?", "write Google cats", "move it on"].each do |words|
      assert_raises(Wrangle::Instant::NotUnderstood, words) { plan(words) }
    end
    ["type Google cats", "type put Notes on the left", "type open display settings"].each do |words|
      assert_equal "type", plan(words).first["action"]
    end
    assert_equal "click", plan("click Google").first["action"]
    assert_equal "Google", plan("open Google").first["app"]
    assert_raises(Wrangle::Instant::NotUnderstood) { Wrangle::Instant.new(here: true).steps("Google cats") }
  end
end
