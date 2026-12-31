# frozen_string_literal: true

require_relative "test_helper"
require "json"
require "open3"
require "wrangle/instant"

class InstantTest < Minitest::Test
  def linux(request) = Wrangle::Instant.new(launcher: "super+space").steps(request).map { short(_1) }
  def mac(request) = Wrangle::Instant.new(mac: true).steps(request).map { short(_1) }
  def short(step) = step.except("wait").values

  def refused(request)
    assert_raises(Wrangle::Instant::NotUnderstood, request) { Wrangle::Instant.new.steps(request) }.message
  end

  def test_page_commands
    browser = Wrangle::Instant.new(here: true, front: "Chromium")
    editor = Wrangle::Instant.new(here: true, front: "Canvas")
    ["refresh", "reload the tab", "refresh the page"].each do |words|
      assert_equal "super+r", browser.steps(words, by_sound: true).first["key"]
      assert_raises(Wrangle::Instant::NotUnderstood) { editor.steps(words, by_sound: true) }
    end
    assert_raises(Wrangle::Instant::NotUnderstood) { editor.steps("move the mouse to the left", by_sound: true) }
    %w[tab page window].each do |noun|
      assert_equal browser.steps("scroll down"), browser.steps("scroll the #{noun}", by_sound: true)
    end
    ["a hundred and five leaves", "1,200 leaves"].each do |label|
      assert_equal label, browser.steps("click #{label}", by_sound: true).first["says"]
    end
  end

  def test_controls_are_not_corrected_app_names
    rules = Wrangle::Instant.new(here: true)
    ["stop", "wait", "cancel", "never mind", "leave it", "delete it", "send it"].each do |control|
      ["open Atlas, no, ", "open Atlas no "].each do |prefix|
        assert_raises(Wrangle::Instant::NotUnderstood, control) { rules.steps(prefix + control, by_sound: true) }
      end
    end
  end

  def test_named_scroll_begins_with_an_open
    rules = Wrangle::Instant.new(here: true)
    want = rules.steps("open Atlas then scroll down")
    assert_equal want, rules.steps("in Atlas, scroll down")
    assert_equal want, rules.steps("in Atlas scroll down")
    assert_equal want, rules.steps("scroll down in Atlas")
    ["open Book, no, Atlas", "open Book no Atlas", "open Book, no Atlas"].each do |correction|
      assert_equal rules.steps("open Atlas"), rules.steps(correction)
    end
    refused("in Atlas, scroll down")
  end

  def test_local_scroll_in_an_app_uses_the_existing_sequence
    rules = Wrangle::Instant.new(here: true)
    assert_equal rules.steps("open Sample Reader and then scroll down"), rules.steps("scroll down in Sample Reader")
    assert_equal rules.steps("open Sample Reader and scroll to the bottom"),
                 rules.steps("in Sample Reader, scroll to the bottom")
    ["scroll down in example.org", "in Reader, send it", "scroll down in Reader and explain"].each do |text|
      assert_raises(Wrangle::Instant::NotUnderstood) { rules.steps(text) }
    end
    refused("scroll down in Reader")
  end

  def test_scroll_prepositions_do_not_always_name_apps
    rules = Wrangle::Instant.new(here: true)
    ["in 5 minutes, scroll down", "scroll up in case", "scroll down in there",
     "press command to open", "press recommendation to"].each do |text|
      assert_raises(Wrangle::Instant::NotUnderstood, text) { rules.steps(text) }
    end
  end

  def test_spoken_digit_immediately_after_a_modifier
    rules = Wrangle::Instant.new(here: true)
    %w[two to too].each do |word|
      assert_equal rules.steps("go to Reader and press command 2"),
                   rules.steps("go to Reader and press command #{word}")
    end
    assert_equal rules.steps("press option 0"), rules.steps("press option zero")
    ["press two", "press to", "press command key two"].each do |text|
      assert_raises(Wrangle::Instant::NotUnderstood) { rules.steps(text) }
    end
    assert_equal "command two", rules.steps("type command two").first["text"]
  end

  def test_playback_is_a_whole_local_mac_phrase
    rules = Wrangle::Instant.new(here: true)
    { "pause" => ["pause", "pause it", "pause that", "hit pause"],
      "play" => ["play", "hit play", "play it"] }.each do |action, phrases|
      phrases.each do |phrase|
        assert_equal [{ "action" => action }], rules.steps("Okay, could you #{phrase.capitalize}, please?")
        refused(phrase)
      end
    end
  end

  def test_transport_clicks_keep_the_original_label_for_non_watch_pages
    %w[Notes Safari].each do |front|
      rules = Wrangle::Instant.new(here: true, front:)
      { "Click play." => "play", "click pause" => "pause", "press play" => "play", "press pause" => "pause",
        "click the play button" => "the play button", "click play on YouTube" => "play on YouTube",
        "play the YouTube video" => "play" }.each do |phrase, label|
        assert_equal [{ "action" => "click", "says" => label, "wait" => 0.2 }], rules.steps(phrase)
      end
    end
  end

  def test_named_playback
    rules = Wrangle::Instant.new(here: true)
    { "YouTube" => ["the video", "youtube"], "Music" => ["Music", "Apple Music"],
      "Spotify" => ["Spotify"], "the music" => ["the music", "the song"] }.each do |app, names|
      names.product(%w[pause play resume]).each do |name, verb|
        phrase = "#{verb} #{name}"
        assert_equal [{ "action" => verb == "pause" ? "pause" : "play", "app" => app }], rules.steps(phrase)
        refused(phrase)
      end
    end
    assert_equal "open", rules.steps("open Spotify").first["action"]
    ["play some jazz", "play the next video", "play Hackintosh", "pause the agent", "resume", "play music by X",
     "stop the music"].each do |phrase|
      assert_raises(Wrangle::Instant::NotUnderstood) { rules.steps(phrase) }
    end
    assert_equal [{ "action" => "type", "text" => "pause" }], rules.steps("type pause")
    assert_equal [{ "action" => "pause" }], rules.steps("Can you pause it?")
    assert_equal [{ "action" => "play" }], rules.steps("Hit play!")
    # Between other steps it may be a wait.
    ["scroll down, pause, scroll down", "type hello, then hit pause", "scroll up and play it"].each do |phrase|
      steps = begin
        rules.steps(phrase)
      rescue Wrangle::Instant::NotUnderstood
        []
      end
      assert_empty steps.map { _1["action"] } & %w[play pause], phrase
    end
    steps = rules.steps("scroll up, then pause the video")
    assert_equal(%w[wheel pause], steps.map { _1["action"] })
    assert_raises(Wrangle::Instant::NotUnderstood) { Wrangle::Instant.new(here: true, linux: true).steps("play") }
  end

  def test_the_front_window_is_placed_by_plain_words
    rules = Wrangle::Instant.new(here: true)
    { "Awesome. Can you put that as the top half of my screen?" => "top-half", "left half" => "left-half",
      "snap this window to the right side" => "right-half", "move it to the upper left corner" => "top-left",
      "first 2/3" => "first-two-thirds", "center third" => "center-third", "middle third" => "middle-third",
      "put this on the second fourth" => "second-fourth", "bottom middle sixth" => "bottom-center-sixth",
      "move the window to the right" => "move-right", "maximize this window" => "full",
      "almost maximize" => "almost-full", "center this window" => "center", "make it bigger" => "larger",
      "send this to the other monitor" => "next-display", "toggle full screen" => "fullscreen",
      "exit full screen" => "exit-fullscreen", "move it to the left" => "move-left", "move this right" => "move-right",
      "put it on the left" => "left-half", "move it to the left half" => "left-half",
      "minimize this window" => "minimize", "restore the window" => "restore" }.each do |said, to|
      assert_equal [{ "action" => "place", "to" => to }], rules.steps(said), said
    end
    assert_equal "ctrl+Right", rules.steps("switch to the next space")[0]["key"]
    ["move that paragraph to the top", "top left", "put it in the notes", "move it to the top", "middle left",
     "middle right", "middle", "put this in the middle left", "move that paragraph to the left"].each do |said|
      assert_raises(Wrangle::Instant::NotUnderstood, said) { rules.steps(said) }
    end
    assert_equal rules.steps("open ChatGPT"), rules.steps("Open ChatGPT, the app.")
  end

  def test_the_mac_tool_knows_every_window_position
    swift = File.read(File.expand_path("../vnc/Sources/VNCCore/Placement.swift", __dir__))
    built = %w[first second third last].flat_map { ["#{_1}-fourth", "top-#{_1}-fourth"] } +
            %w[left center right].flat_map { ["top-#{_1}-sixth", "bottom-#{_1}-sixth"] }
    unknown = Wrangle::WindowWords::NAMES.values.uniq.reject { swift.include?(%("#{_1}")) || built.include?(_1) }

    assert_empty unknown
  end

  def test_spoken_lead_ins_and_hesitations_are_skipped
    rules = Wrangle::Instant.new(here: true)
    assert_equal rules.steps("open Notes"), rules.steps("Alright, can you open Notes, please?")
    assert_equal rules.steps("click Study Bible"), rules.steps("Wrangle, click uh Study Bible")
    assert_equal rules.steps("open https://uh.edu"), rules.steps("open uh.edu")
    assert_equal rules.steps("open https://uh.edu"), rules.steps("um, open uh uh.edu")
    assert_equal "uh-oh", rules.steps("click uh-oh")[0]["says"]
    assert_equal "um please hold", rules.steps("okay type um please hold")[0]["text"]
  end

  def test_filler_before_a_plain_request_but_not_in_a_label_or_text
    rules = Wrangle::Instant.new(here: true)
    { "okay, open Safari" => "open Safari", "um click billing" => "click billing",
      "thanks, now scroll down" => "scroll down", "hmm click okay" => "click okay",
      "Thank you, open Notes" => "open Notes", "wow, type thank you" => "type thank you",
      "Hmm, okay, click Thanks" => "click Thanks", "You’re welcome. Type bye" => "Type bye" }.each do |said, plain|
      assert_equal rules.steps(plain), rules.steps(said), said
    end
    ["nice cut", "nice save", "nice paste", "great back", "thank you and close tab", "cool undo"].each do |praise|
      assert_raises(Wrangle::Error, praise) { rules.steps(praise) }
    end
    %w[Um Uh Hmm OK Thanks].each do |label|
      assert_equal label, rules.steps("click #{label}").first.fetch("says")
    end
  end

  def test_a_shortcut_uses_the_guests_own_keys
    ["next tab", "Next tab.", "go to next tab", "switch to the next tab"].each do |request|
      assert_equal [%w[key ctrl+Tab]], linux(request), request
    end
    assert_equal [%w[key ctrl+t]], linux("open a new tab")
    assert_equal [%w[key super+t]], mac("open a new tab")
    assert_equal [%w[key alt+Left]], linux("go back")
    assert_equal [%w[key ctrl+r]], linux("refresh")
  end

  def test_keys_are_pressed_by_name
    assert_equal [%w[key ctrl+shift+t]], linux("press ctrl+shift+t")
    assert_equal [%w[key super+Return]], linux("press the super enter key")
    assert_equal [%w[key Page_Down]], linux("press page down")
    assert_equal [%w[key F5]], linux("hit f5")
    refused("press the red button")
    refused("press ctrl+banana")
  end

  def test_several_parts_become_one_batch
    assert_equal [%w[key ctrl+t], %w[key ctrl+l], ["type", "example.com\n"]], linux("new tab, then open example.com")
    assert_equal [%w[click File], ["click", "Save As"], %w[type report], %w[key Return]],
                 linux("click File then click Save As, type report and press enter")
  end

  def test_a_full_stop_that_ends_the_sentence_is_not_part_of_a_name
    assert_equal [%w[click Save]], linux("Click Save.")
    assert_equal [["click", "Open Settings", 2]], linux("Double click Open Settings.")
    assert_equal [%w[click Save], %w[type hi.]], linux("Click Save. Then type hi.")
    assert_equal [%w[click Save]], linux('click "Save".')
    assert_equal [%w[click Save.]], linux('click "Save."'), "a quoted name is kept as said"
    assert_equal [["click", "Save As..."]], linux("click Save As...")
    refused("click .")
  end

  # Told by what it is like, not by its name: that takes eyes, so it is the agent's.
  def test_a_click_that_describes_its_target_is_not_a_label
    ["the one with the M6 chip in the title", "the one that says M6", "The one with the M6 chip.", "that one",
     "the first result", "the second Add to cart", "the last one", "the top result", "the 3rd video", "first link",
     "the button with a gear", "the blue link that says more", "on the email from Bob"].each do |target|
      assert_match(/describes what to click.*in quotes/, refused("Click #{target}"), target)
    end
    refused("double click the second photo")
    refused("click File then click the last item")
  end

  def test_a_name_that_starts_like_a_description_is_still_a_label
    ["First Name", "Last Page", "last page", "Top Stories", "The Last Kingdom", "The One Show", "One Drive",
     "Second Life", "The One With the Embryos", "the Save", "Sign in with Google", "Firstborn",
     "Photos from iPhone", "Topics"]
      .each { assert_equal [["click", _1]], linux("click #{_1}") }
    assert_equal [["click", "the second result"]], linux('click "the second result"')
  end

  def test_a_card_picks_one_of_several_that_say_the_same
    near = ->(text) { Wrangle::Instant.new(here: true).steps(text).first.values_at("says", "near", "number") }
    assert_equal ["Edit", "Blue Lamp", nil], near.call('click "Edit" for "Blue Lamp"')
    assert_equal ["Edit", "Tea and more", nil], near.call('click the "Edit" button next to "Tea and more"')
    assert_equal ["Edit", nil, 5], near.call('click the fifth "Edit"')
    assert_equal ["Edit for Blue Lamp", nil, nil], near.call("click Edit for Blue Lamp")
  end

  def test_a_number_picks_one_of_several_that_say_the_same
    { "the second" => 2, "first" => 1, "the last" => -1, "the 12th" => 12 }.each do |which, number|
      assert_equal [["click", "Add to cart", number]], linux(%(click #{which} "Add to cart"))
    end
    assert_equal [["click", "a.png", 3, 2]], linux("double click the third “a.png”")
    # A Linux desktop clicks only what is there once.
    assert_raises(Wrangle::Instant::NotUnderstood) do
      Wrangle::Instant.new(here: true, linux: true).steps('click the second "Save"')
    end
  end

  def test_close_the_window
    requests = ["close window", "Close the window.", "close this window", "please close the window"]
    here = ->(options, request) { Wrangle::Instant.new(here: true, **options).steps(request).map { short(_1) } }
    requests.each do |request|
      assert_equal [%w[key super+w]], here.call({}, request), request
      assert_equal [%w[key super+w]], mac(request), request
      assert_equal [%w[key super+w]], linux(request), request
      assert_equal [%w[close]], here.call({ linux: true }, request), request
    end
    assert_equal [["click", "close window"]], linux("click close window")
    refused("close all windows")
  end

  def test_quoted_text_is_kept_whole
    assert_equal [["type", "Salt and pepper, then Tea"]], linux('type "Salt and pepper, then Tea"')
    assert_equal [["click", "Find and Replace"]], linux('click "Find and Replace"')
  end

  # What follows "type" is the user's own words, up to a "then".
  def test_unquoted_text_to_type_is_taken_whole
    ["hello, world and more", "salt and pepper", "1,000, and so on", "a  ,  b", "copy and paste", "now and then",
     "and so on", "point, click and drag", "get up and go to work", "old tab, new tab", "rock-and-roll, baby",
     'say "hi, then bye", ok', '"a", "b"', '"a" and "b"', "hello,", "I love it, the app", "um, please"].each do |text|
      assert_equal [["type", text]], linux("type #{text}"), text
    end
    ["type hello, world and more then press Return", "type hello, world and more, and then press Return"].each do |said|
      assert_equal [["type", "hello, world and more"], %w[key Return]], linux(said), said
    end
    assert_equal [["type", "now and then"], %w[key Return]], linux("type now and then, then press Return")
    assert_equal [["type", 'say "hi" now']], linux('type "say "hi" now"')
    steps = Wrangle::Instant.new(here: true).steps("open Notes then type I love it, the app")
    assert_equal([["open", "Notes"], ["type", "I love it, the app"]], steps.map { short(_1) })
    refused("type")
    refused("type then press enter")
    refused("type if so then so be it")
  end

  # "Type hi and press enter" is how people speak: an "and" or a comma right before a command still ends the text.
  def test_text_to_type_ends_before_a_command
    here = ->(request) { Wrangle::Instant.new(here: true).steps(request).map { short(_1) } }
    { "press enter" => %w[key Return], "hit tab" => %w[key Tab], "click Save" => %w[click Save],
      "scroll down" => %w[wheel down], "open Notes" => %w[open Notes], "type b, c" => ["type", "b, c"],
      "switch to Safari" => %w[open Safari], "hide Slack" => %w[hide Slack], "select all" => %w[key super+a],
      "copy it" => %w[key super+c], "close this tab" => %w[key super+w], "go to the next tab" => %w[key ctrl+Tab],
      "go to example.com" => %w[open https://example.com] }.each do |command, step|
      [" and ", ", ", ", and ", " then ", " then, "].each do |gap|
        assert_equal [["type", "a, b"], step], here.call("type a, b#{gap}#{command}"), "#{gap}#{command}"
      end
    end
    # Meant as a command, or not: it is refused, never typed and never guessed at.
    ["type hi and press the red button", "type we sang and hit the road", "type hi and please press enter"]
      .each { refused(_1) }
  end

  # A send, save or delete at the very end was most likely meant as a command, and wrangle knows none like it.
  def test_a_send_at_the_end_of_the_text_is_never_typed
    ["send it", "submit", "post it", "delete it", "undo", "undo that", "save", "save this", "reply", "publish it",
     "send the message", "Send it.", "now send it", "send it, please", "uh, send it", "send it to Bob",
     "please go ahead and send it"].each do |ending|
      ["type I'm running late and #{ending}", "open Slack and type I'm running late, #{ending}",
       "type I'm running late, and #{ending}", "type I'm late and #{ending} then press enter",
       "type say \"hi\" and #{ending}", "type \"hi\" and #{ending}"].each do |request|
        [{ here: true }, {}, { here: true, linux: true }].each do |options|
          assert_raises(Wrangle::Instant::NotUnderstood, request) { Wrangle::Instant.new(**options).steps(request) }
        end
      end
    end
    assert_match(/and send it/, refused("type I'm running late and send it"))
    ["we should send it to Bob and post it on Friday", "send it and thank them", "save and close", "send it",
     "I will send it", "bread and postcards", '"we pack and send it"'].each do |text|
      assert_equal [["type", text.delete('"')]], linux("type #{text}"), text
    end
    assert_equal [%w[type hi], %w[key ctrl+s]], linux("type hi then save")
  end

  def test_one_part_that_is_not_understood_refuses_everything
    assert_match(/"make it bold"/, refused("select all then make it bold"))
    refused("")
    refused("then")
    refused("delete this page")
    refused("find the cheapest flight")
    assert_match(/16 is the most/, refused((["undo"] * 17).join(" then ")))
  end

  def test_this_mac_opens_apps_and_addresses_itself
    here = ->(request) { Wrangle::Instant.new(here: true).steps(request).map { short(_1) } }
    assert_equal [%w[open TextEdit], %w[type hi]], here.call("open TextEdit, then type hi")
    assert_equal [%w[open https://example.com]], here.call("open example.com")
    assert_equal [%w[open http://localhost:3000/a]], here.call("go to localhost:3000/a")
    assert_equal [%w[key super+t]], here.call("new tab")
    assert_equal [%w[wheel down], %w[wheel top]], here.call("scroll down, then scroll to top")
    assert_equal [%w[key Page_Down]], here.call("press page down")
  end

  def test_accents_survive_a_shell_that_names_no_language
    exe = File.expand_path("../exe/wrangle", __dir__)
    out, = Open3.capture2e({ "LC_ALL" => "C" }, RbConfig.ruby, exe, "do", 'type "é 👩🏽‍💻"', "--here", "--dry-run")
    assert_equal "é 👩🏽‍💻", JSON.parse(out.dup.force_encoding("UTF-8")).first["text"]
    assert_raises(Wrangle::Instant::NotUnderstood) { Wrangle::Instant.new.steps("type \xFF") }
  end

  def test_the_command_line_picks_the_mac_or_the_guest
    exe = File.expand_path("../exe/wrangle", __dir__)
    run = lambda do |*argv|
      out, = Open3.capture2e({ "WRANGLE_VNC_USERNAME" => nil }, RbConfig.ruby, exe, "do", *argv, "--dry-run")
      JSON.parse(out).first
    end
    assert_equal "ctrl+t", run.call("new tab")["key"]
    mine = Wrangle::Platform.linux? ? "ctrl+t" : "super+t" # --here means this computer's own shortcuts
    [%w[--here], %w[--app Safari], %w[--app=Safari], %w[--front]].each do |flags|
      assert_equal mine, run.call("new tab", *flags)["key"]
    end
  end

  def test_hiding_an_app_by_name_is_only_for_this_mac
    mac = Wrangle::Instant.new(here: true)
    assert_equal [{ "action" => "hide", "app" => "Slack" }], mac.steps("Hide Slack.")
    ["hide", "hide this app", "hide the window"].each { assert_equal "super+h", mac.steps(_1).first["key"] }
    ["hide the sidebar", "hide all", "hide others"].each do |request|
      assert_raises(Wrangle::Instant::NotUnderstood) { mac.steps(request) }
    end
    [Wrangle::Instant.new(here: true, linux: true), Wrangle::Instant.new(mac: true)].each do |other|
      assert_raises(Wrangle::Instant::NotUnderstood) { other.steps("hide Slack") }
    end
  end

  def test_clicks_and_apps
    assert_equal [["click", "Photo", 2]], linux("double click Photo")
    assert_equal [%w[click Photo right]], linux("right click on Photo")
    assert_equal [%w[key super+space], %w[type calculator], %w[key Return]], linux("open calculator")
    assert_match(/WRANGLE_VNC_LAUNCHER/, refused("open calculator"))
    assert_equal [%w[key ctrl+l], ["type", "127.0.0.1:8123\n"]], linux("open 127.0.0.1:8123")
  end

  # A part nobody here understands refuses all of it, so the voice app hands the agent the whole sentence and does not
  # right click by itself first.
  def test_a_right_click_and_what_to_pick_after_it_stay_one_request
    here = Wrangle::Instant.new(here: true)
    ["right click on Rose and close the session", "Right click on Rose, and close the session",
     "right click on Rose then close the session"].each do |request|
      assert_raises(Wrangle::Instant::NotUnderstood, request) { here.steps(request) }
    end
    assert_equal(%w[click Rose right], short(here.steps("right click on Rose").first))
  end

  # What the voice app sends after its cleanup of Parakeet's sentences (voice/Sources/VoiceCore/Spoken.swift).
  def test_the_voice_apps_cleaned_transcripts
    here = ->(request) { Wrangle::Instant.new(here: true).steps(request).map { short(_1) } }
    assert_equal [%w[hide slack]], here.call("Hide slack")
    assert_equal [%w[open https://github.com]], here.call("Open github.com")
    assert_equal [%w[key super+shift+t]], here.call("Press Command Shift T")
    assert_equal [%w[click Submit]], here.call("Click Submit")
    assert_equal [["click", "save", 2]], here.call("Double click save")
    assert_equal [%w[open Safari], ["type", "hello world"]], here.call("Open Safari, then type hello world")
    assert_equal [%w[open Safari], %w[key Return]], here.call("Open Safari, Then press Enter")
  end

  # "Open GitHub billing in Safari": the agent asked for "open https://github.com in Safari".
  def test_an_address_may_name_a_browser
    here = Wrangle::Instant.new(here: true)
    open = ->(app = nil) { [{ "action" => "open", "url" => "https://github.com", "app" => app }.compact] }
    ["open https://github.com in Safari", "Open github.com in Safari.", "go to github.com using Safari",
     "open github.com in the Safari app"].each { assert_equal open["Safari"], here.steps(_1), _1 }
    assert_equal open["Google Chrome"], here.steps("open github.com in Chrome")
    ["open github.com", "open github.com in my browser", "open github.com in a new tab", "open a new tab to github.com",
     "open github.com in the default browser"].each { assert_equal open[], here.steps(_1), _1 }
    ["open github.com in 5 minutes", "open github.com in Terminal", "open github.com in Notes",
     "open GitHub billing in Safari", "open a new tab to the pricing page", "open report.pdf in Chrome",
     "open README.md in Safari", "switch to github.com in Safari", "focus on github.com in Safari"].each do |request|
      assert_raises(Wrangle::Instant::NotUnderstood, request) { here.steps(request) }
    end
    assert_equal "https://obsidian.md", here.steps("open https://obsidian.md in Safari").first["url"]
    steps = here.steps("open github.com in Safari and then scroll down")
    assert_equal(%w[open wheel], steps.map { _1["action"] })
    linux = Wrangle::Instant.new(here: true, linux: true)
    assert_equal open[], linux.steps("open github.com in my browser")
    assert_raises(Wrangle::Instant::NotUnderstood) { linux.steps("open github.com in Firefox") }
  end

  def test_on_this_computer_focus_and_switch_to_bring_an_app_forward
    here = Wrangle::Instant.new(here: true)
    ["focus Safari", "Focus Safari.", "switch to Safari", "bring up Safari", "focus on Safari"].each do |request|
      assert_equal [{ "action" => "open", "app" => "Safari" }], here.steps(request), request
    end
    ["focus on the search bar", "show Safari", "focus my attention on this please now"].each do |request|
      assert_raises(Wrangle::Instant::NotUnderstood, request) { here.steps(request) }
    end
    assert_equal "key", here.steps("switch to next tab").first["action"]
  end

  # Loose requests stay with the agent, which can see the screen; elsewhere than on this Mac there is no select.
  def test_selecting_text_on_this_mac
    here = Wrangle::Instant.new(here: true)
    {
      "select the word budget." => { "says" => "budget" },
      'Select "Main Street, 12 and 14"' => { "says" => "Main Street, 12 and 14" },
      "select the second paragraph" => { "unit" => "paragraph", "number" => 2 },
      "select the last sentence" => { "unit" => "sentence", "number" => -1 },
      "select the sentence with budget" => { "says" => "budget", "unit" => "sentence" },
      'select the 3rd "x y"' => { "says" => "x y", "number" => 3 },
      'select from "Dear Ann" to "Yours"' => { "says" => "Dear Ann", "to" => "Yours" }
    }.each { |request, step| assert_equal [{ "action" => "select", **step }], here.steps(request), request }
    assert_equal(%w[select key], here.steps("select the word budget and copy it").map { _1["action"] })
    assert_equal "super+a", here.steps("select all").first["key"]
    ["select the first row", "select Settings", "select the paragraph", "select the paragraph with the address",
     "select the paragraph about money"].each do |request|
      assert_raises(Wrangle::Instant::NotUnderstood, request) { here.steps(request) }
    end
    assert_raises(Wrangle::Instant::NotUnderstood) { Wrangle::Instant.new.steps("select the word budget") }
    [["copy that", "super+c"], ["cut it", "super+x"], ["paste it here", "super+v"]].each do |request, key|
      assert_equal key, here.steps(request).first["key"]
    end
  end

  # Recognition writes TextEdit as two words. They go on as heard: the Mac tool knows which apps there are.
  def test_an_app_name_heard_as_two_words_reaches_the_mac_tool_whole
    here = Wrangle::Instant.new(here: true)
    ["open text edit", "Open text edit.", "switch to text edit", "launch text edit"].each do |request|
      assert_equal [{ "action" => "open", "app" => "text edit" }], here.steps(request), request
    end
    assert_equal [{ "action" => "hide", "app" => "face time" }], here.steps("hide face time")
    assert_equal [{ "action" => "open", "app" => "text-edit" }], here.steps("open text-edit")
  end

  def test_tab_keys_only_where_there_are_tabs
    front = ->(app, request) { Wrangle::Instant.new(here: true, front: app).steps(request).map { short(_1) } }
    ["Safari", "Google Chrome", "Chrome", "Terminal", "Rex", nil].each do |app|
      assert_equal [%w[key super+2]], front.call(app, "go to the second tab")
    end
    ["go to the second tab", "click the 2nd tab", "go to the last tab"].each do |request|
      assert_raises(Wrangle::Instant::NotUnderstood, request) { front.call("Mail", request) }
    end
    assert_equal [%w[open Safari], %w[key super+3]], front.call("Mail", "open Safari then go to the third tab")
    assert_raises(Wrangle::Instant::NotUnderstood) { front.call("Safari", "open Notes then go to the third tab") }
    ["close this tab", "next tab", "previous tab"].each { assert_equal 1, front.call("Mail", _1).size, _1 }
    assert_equal [%w[open safari], %w[key super+w]], front.call("Mail", "close the tab in Safari")
    ["close the tab in Notes", "close this tab in Mail"].each do |request|
      assert_raises(Wrangle::Instant::NotUnderstood, request) { front.call("Safari", request) }
    end
  end

  # With --front the app is looked up, but only for a request where it matters.
  def test_the_front_app_is_looked_up_for_a_tab_by_number_only
    asked = 0
    front = ->(name) { Wrangle::Instant.new(here: true, front: -> { (asked += 1) && name }) }
    assert_raises(Wrangle::Instant::NotUnderstood) { front.call("Notes").steps("second tab") }
    assert_equal "super+2", front.call("Safari").steps("second tab")[0]["key"]
    assert_equal 2, asked
    ["next tab", "click Save", "go to the 2nd tab in Safari", "open Safari then tab two"].each do |request|
      front.call("Notes").steps(request)
    end
    assert_equal 2, asked
  end

  def test_tabs_by_number
    here = ->(request) { Wrangle::Instant.new(here: true).steps(request).map { short(_1) } }
    ["go to the second tab", "Okay, go to the 2nd tab.", "switch to tab two", "tab 2", "second tab",
     "Can you go to the second tab?", "go to tab number two", "open the second tab",
     "Click the second tab.", "click on the 2nd tab"].each do |request|
      assert_equal [%w[key super+2]], here.call(request), request
    end
    assert_equal [%w[key super+1]], here.call("first tab")
    assert_equal [%w[key super+8]], here.call("go to the eighth tab")
    ["go to the last tab", "switch to the last tab"].each { assert_equal [%w[key super+9]], here.call(_1), _1 }
    ["go back one tab", "jump over one tab", "go two tab", "you close this tab",
     "did you go to the next tab"].each do |request|
      assert_raises(Wrangle::Instant::NotUnderstood, request) { Wrangle::Instant.new(here: true).steps(request) }
    end
    ["last tab", "previous tab", "go to the previous tab", "You go to the previous tab.", "go the previous tab",
     "You go back to the previous tab", "Can you go to the previous tab?"].each do |request|
      assert_equal [%w[key ctrl+shift+Tab]], here.call(request), request
    end
    ["close this tab", "close the tab", "Close the current tab."].each do |request|
      assert_equal [%w[key super+w]], here.call(request), request
    end
    assert_equal [%w[key alt+2]], linux("go to the second tab")
    assert_equal [%w[key super+2]], mac("go to the second tab")
    ["go to the ninth tab", "go to tab 12", "close the second tab"].each { refused(_1) }
  end

  def test_tabs_in_a_named_app
    here = ->(request) { Wrangle::Instant.new(here: true).steps(request).map { short(_1) } }
    assert_equal [%w[open safari], %w[key super+2]], here.call("Okay, go to the 2nd tab in Safari")
    assert_equal [["open", "Google Chrome"], %w[key super+3]], here.call("switch to tab three in the Chrome browser")
    assert_equal [%w[open safari], %w[key super+9]], here.call("the last tab in Safari")
    assert_equal [%w[open safari], %w[key ctrl+Tab]], here.call("next tab in Safari")
    assert_equal [%w[open safari], %w[key super+w]], here.call("close this tab in Safari")
    assert_equal [%w[open safari], %w[key super+2], %w[key super+r]],
                 here.call("go to the second tab in Safari and reload")
    # Command-2 is a view in Finder, and "this window" is no app.
    ["go to the second tab in Finder", "go to the second tab in this window"].each do |request|
      assert_raises(Wrangle::Instant::NotUnderstood, request) { here.call(request) }
    end
  end

  def test_things_on_the_screen_are_not_app_names
    [Wrangle::Instant.new(here: true), Wrangle::Instant.new(launcher: "super+space")].each do |rules|
      ["go to the pricing page", "open my chat", "open that", "go to that link", "switch to the pricing tab",
       "switch to pricing tab", "open the send button", "go to pricing page", "go to settings in Safari",
       "go to the second window", "go to tab bar"].each do |request|
        assert_raises(Wrangle::Instant::NotUnderstood, request) { rules.steps(request) }
      end
    end
    here = Wrangle::Instant.new(here: true)
    ["Pages", "Google Chat", "Messages", "System Settings", "Windows App", "Theine", "The Unarchiver", "Tabby",
     "Mythic"].each { assert_equal _1, here.steps("open #{_1}").first["app"] }
    assert_equal "My Page", here.steps('open "My Page"').first["app"]
    assert_equal "https://my.page", here.steps("go to my.page").first["url"]
  end
end
