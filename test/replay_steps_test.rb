# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"

class ReplayStepsTest < Minitest::Test
  def ran(step, app: "Safari", bundle: "com.apple.Safari", site: "github.com", said: true, changed: true)
    { "step" => step, "app" => app, "bundle" => bundle, "site" => site, "said" => said, "changed" => changed }
  end

  def ending(app: "Safari", bundle: "com.apple.Safari", site: "github.com")
    { "app" => app, "bundle" => bundle, "site" => site }
  end

  def check(steps, name: "go to billing", request: "Open billing", end_at: ending)
    Wrangle::ReplaySteps.check("name" => name, "request" => request, "ran" => steps, "end" => end_at)
  end

  def error(steps, **)
    assert_raises(Wrangle::ReplaySteps::Invalid) { check(steps, **) }.message
  end

  def click(says, **more) = { "action" => "click", "says" => says, "wait" => 0.2 }.merge(more)

  def test_a_clean_path_becomes_a_routine_and_card
    result = check([ran({ "action" => "open", "url" => "https://github.com/settings/billing" }, app: "browser",
                                                                                                bundle: "", site: "")])
    routine = result["routine"]
    assert_equal "go to billing", routine["name"]
    assert_equal "Open billing", routine["request"]
    assert_equal ["Open https://github.com/settings/billing"], result["card"]
    assert_equal [{ "step" => { "action" => "open", "url" => "https://github.com/settings/billing" },
                    "app" => "browser", "bundle" => "", "site" => "" }], routine["steps"]
    assert_equal ending, routine["end"]
    assert_empty result["left_out"]
  end

  def test_unknown_fields_are_refused_by_the_explicit_list_for_each_action
    assert_match(/evil/, error([ran(click("Save", "evil" => 1))]))
    assert_match(/other/, error([ran({ "action" => "key", "key" => "super+a", "other" => true })]))
    type_step = { "action" => "type", "text" => "hi", "junk" => 1 }
    typed = ran(type_step, app: "Notes", bundle: "com.apple.Notes", site: "")
    assert_match(/junk/, error([typed]))
    extra = ran(click("Save"))
    extra["evil"] = 1
    assert_match(/evil/, error([extra]))
    assert_match(/evil/, assert_raises(Wrangle::ReplaySteps::Invalid) do
      Wrangle::ReplaySteps.check("name" => "go to billing", "request" => "Open billing", "ran" => [ran(click("Save"))],
                                 "end" => ending, "evil" => 1)
    end.message)
  end

  def test_known_fields_stay_and_an_empty_optional_field_is_dropped
    result = check([ran(click("Save", "number" => nil), app: "Notes", bundle: "com.apple.Notes", site: "")])
    assert_equal({ "action" => "click", "says" => "Save", "wait" => 0.2 },
                 result["routine"]["steps"][1]["step"])
  end

  def test_unchanged_steps_and_a_repeated_open_are_left_out
    result = check([
                     ran({ "action" => "open", "app" => "Notes" }, app: "Notes", bundle: "com.apple.Notes", site: ""),
                     ran({ "action" => "open", "app" => "Notes" }, app: "Notes", bundle: "com.apple.Notes", site: ""),
                     ran({ "action" => "type", "text" => "hello" }, app: "Notes", bundle: "com.apple.Notes", site: "",
                                                                    changed: false),
                     ran({ "action" => "key", "key" => "super+s" }, app: "Notes", bundle: "com.apple.Notes", site: "",
                                                                    changed: false),
                     ran(click("Save"), app: "Notes", bundle: "com.apple.Notes", site: "")
                   ])
    steps = result["routine"]["steps"].map { _1["step"] }
    assert_equal(%w[open click], steps.map { _1["action"] })
  end

  def test_non_browser_before_an_unnamed_address_is_saved_and_replays_without_a_site
    saved = check([ran(click("Blue"), app: "Arc Studio", bundle: "demo.studio", site: ""),
                   ran({ "action" => "open", "url" => "https://example.org" }, app: "browser", bundle: "", site: "")])
    routine = saved["routine"]
    assert_equal(%w[open click open], routine["steps"].map { _1["step"]["action"] })
    Wrangle::ReplaySteps.validate(routine)
  end

  def test_an_open_with_an_address_drops_earlier_steps_in_that_browser_only
    steps = [
      ran(click("Two"), app: "Notes", bundle: "com.apple.Notes", site: ""),
      ran(click("One")),
      ran(click("Three")),
      ran({ "action" => "open", "url" => "https://github.com/settings/billing", "app" => "Safari" }, site: "")
    ]
    result = check(steps)
    steps = result["routine"]["steps"]
    assert_equal(%w[open click open], steps.map { |entry| entry["step"]["action"] })
    assert_equal "Notes", steps.first["step"]["app"]
    assert_equal(["Two", "https://github.com/settings/billing"],
                 steps.drop(1).map { |entry| entry["step"]["says"] || entry["step"]["url"] })
  end

  def test_unsaid_typed_text_is_left_out_with_everything_after_it
    steps = [
      ran(click("Compose")),
      ran({ "action" => "type", "text" => "the agent wrote this" }, app: "Mail", bundle: "com.apple.mail",
                                                                    site: "", said: false),
      ran(click("Send"), app: "Mail", bundle: "com.apple.mail", site: "")
    ]
    result = check(steps)
    assert_equal ["the text the agent wrote and the 1 steps after it"], result["left_out"]
    assert_equal(%w[open click], result["routine"]["steps"].map { _1["step"]["action"] })
    assert_equal "Compose", result["routine"]["steps"].last["step"]["says"]
  end

  def test_unsaid_typed_text_at_the_end_says_only_that
    result = check([ran(click("Compose")),
                    ran({ "action" => "type", "text" => "secret words" }, app: "Mail", bundle: "com.apple.mail",
                                                                          site: "", said: false)])
    assert_equal ["the text the agent wrote"], result["left_out"]
  end

  def test_an_unnamed_address_drops_steps_in_any_browser_and_an_open_of_one
    steps = [
      ran(click("Profile")),
      ran(click("Overview")),
      ran({ "action" => "open", "url" => "https://github.com/settings/billing" },
          app: "browser", bundle: "", site: "")
    ]
    result = check(steps)
    assert_equal [{ "step" => { "action" => "open", "url" => "https://github.com/settings/billing" },
                    "app" => "browser", "bundle" => "", "site" => "" }], result["routine"]["steps"]
    safari = [ran({ "action" => "open", "app" => "Safari" }),
              ran({ "action" => "open", "url" => "https://github.com/settings/billing" },
                  app: "browser", bundle: "", site: "")]
    urls = check(safari)["routine"]["steps"].map { _1["step"]["url"] }
    assert_equal ["https://github.com/settings/billing"], urls
  end

  def test_an_entry_that_is_not_an_open_needs_an_app_when_saving_and_at_run_time
    notes = { app: "Notes", bundle: "com.apple.Notes", site: "" }
    steps = [ran({ "action" => "open", "app" => "Notes" }, **notes),
             ran({ "action" => "click", "says" => "Save" }, app: "", bundle: "", site: "")]
    assert_match(/no app/, error(steps))
    good = check([ran({ "action" => "open", "app" => "Notes" }, **notes),
                  ran({ "action" => "click", "says" => "Save" }, **notes)])["routine"]
    bad = JSON.parse(JSON.generate(good))
    bad["steps"][1]["app"] = ""
    assert_match(/no app/, assert_raises(Wrangle::ReplaySteps::Invalid) do
      Wrangle::ReplaySteps.validate(bad)
    end.message)
  end

  def test_said_secrets_user_names_and_sensitive_queries_are_refused
    notes = { app: "Notes", bundle: "com.apple.Notes", site: "" }
    assert_match(/secret/, error([ran({ "action" => "type", "text" => "4111 1111 1111 1111" }, **notes)]))
    assert_match(/user name/, error([ran({ "action" => "open", "url" => "https://me@github.com" }, site: "")]))
    assert_match(/query is sensitive/,
                 error([ran({ "action" => "open", "url" => "https://github.com/?q=4111111111111111" }, site: "")]))
  end

  def test_numbered_clicks_are_refused_and_count_the_open_before_them
    message = error([ran(click("Add to cart", "number" => 2), app: "Notes", bundle: "com.apple.Notes", site: "")])
    assert_equal "Step 2 counts places on the page, which can change.", message
    position = ran(click("Add to cart", "x" => 10, "y" => 20), app: "Notes", bundle: "com.apple.Notes", site: "")
    assert_match(/position/, error([position]))
  end

  def test_a_right_click_needs_its_menu_item_next
    right = ran(click("Rose", "button" => "right"), app: "Notes", bundle: "com.apple.Notes", site: "")
    assert_match(/right click/, error([right]))
    escape = ran({ "action" => "key", "key" => "Escape" }, app: "Notes", bundle: "com.apple.Notes", site: "")
    assert_match(/right click/, error([right, escape]))
    result = check([
                     ran(click("Rose", "button" => "right"), app: "Notes", bundle: "com.apple.Notes", site: ""),
                     ran(click("Pin"), app: "Notes", bundle: "com.apple.Notes", site: "")
                   ])
    assert_equal(%w[open click click], result["routine"]["steps"].map { _1["step"]["action"] })
  end

  def test_a_first_step_that_is_not_an_open_gets_one_for_its_app
    result = check([ran(click("Save"), app: "Notes", bundle: "com.apple.Notes", site: "")],
                   end_at: ending(app: "Notes", bundle: "com.apple.Notes", site: ""))
    assert_equal({ "action" => "open", "app" => "Notes" }, result["routine"]["steps"].first["step"])
    assert_equal "", result["routine"]["steps"].first["site"]
  end

  def test_action_not_on_the_list_is_named_and_step_count_is_one_to_twelve
    assert_match(/hide/, error([ran({ "action" => "hide", "app" => "Notes" }, app: "Notes",
                                                                              bundle: "com.apple.Notes", site: "")]))
    assert_match(/no steps/, error([]))
    thirteen = Array.new(12) { ran(click("Save"), app: "Notes", bundle: "com.apple.Notes", site: "") }
    assert_match(/12/, error(thirteen))
  end

  def test_names_follow_the_rules
    steps = [ran({ "action" => "open", "url" => "https://github.com" }, site: "")]
    ["go", "one two three four five six seven", "go to billing!", "a" * 41, "go  to billing"].each do |name|
      assert_match(/name/, error(steps, name:), name)
    end
    assert_match(/already does/, error(steps, name: "next tab"))
    assert_match(/another device/, error(steps, name: "go to my iPhone"))
    assert check(steps, name: "go to billing")["routine"]["name"] == "go to billing"
    assert check(steps, name: "open billing")["routine"]["name"] == "open billing"
  end

  def test_runtime_validation_refuses_actions_and_fields_not_on_the_list
    good = check([ran({ "action" => "open", "url" => "https://github.com" }, site: "")])["routine"]
    assert_equal good, Wrangle::ReplaySteps.validate(good)
    bad_action = JSON.parse(JSON.generate(good))
    bad_action["steps"][0]["step"]["action"] = "hide"
    assert_raises(Wrangle::ReplaySteps::Invalid) { Wrangle::ReplaySteps.validate(bad_action) }
    bad_field = JSON.parse(JSON.generate(good))
    bad_field["steps"][0]["step"]["evil"] = 1
    assert_raises(Wrangle::ReplaySteps::Invalid) { Wrangle::ReplaySteps.validate(bad_field) }
    bad_entry = JSON.parse(JSON.generate(good))
    bad_entry["steps"][0]["evil"] = 1
    assert_raises(Wrangle::ReplaySteps::Invalid) { Wrangle::ReplaySteps.validate(bad_entry) }
    bad_position = JSON.parse(JSON.generate(good))
    bad_position["steps"][0] = { "step" => { "action" => "click", "says" => "Save", "x" => 1 },
                                 "app" => "Safari", "bundle" => "com.apple.Safari", "site" => "github.com" }
    assert_match(/position/, assert_raises(Wrangle::ReplaySteps::Invalid) do
      Wrangle::ReplaySteps.validate(bad_position)
    end.message)
  end

  def test_a_browser_step_without_a_site_is_refused_when_checking_and_validating
    message = "The page's address could not be read, so this was not saved."
    assert_equal message, error([ran(click("Save"), site: "")])
    good = check([ran({ "action" => "open", "url" => "https://github.com" }, site: "")])["routine"]
    bad = JSON.parse(JSON.generate(good))
    bad["steps"] << { "step" => { "action" => "click", "says" => "Save", "wait" => 0.2 },
                      "app" => "Safari", "bundle" => "com.apple.Safari", "site" => "" }
    raised = assert_raises(Wrangle::ReplaySteps::Invalid) { Wrangle::ReplaySteps.validate(bad) }
    assert_equal message, raised.message
    check([ran(click("Save"), app: "Notes", bundle: "com.apple.Notes", site: "")])
  end

  def test_card_lines_are_visible_and_say_where_they_act_when_it_changes
    label = "Save\u202Eevil\u200B\nline"
    steps = [
      ran({ "action" => "open", "url" => "https://github.com" }, app: "Safari", bundle: "com.apple.Safari", site: ""),
      ran(click("Save"), app: "Notes", bundle: "com.apple.Notes", site: ""),
      ran(click(label), app: "Safari", bundle: "com.apple.Safari", site: "github.com"),
      ran(click("Next"), app: "Safari", bundle: "com.apple.Safari", site: "github.com")
    ]
    card = check(steps, end_at: ending(app: "Notes", bundle: "com.apple.Notes", site: ""))["card"]
    assert_equal "Open https://github.com", card[0]
    assert_equal "Click “Save” in Notes", card[1]
    assert_equal "Click “#{Wrangle::AgentGuard.visible(label)}” on github.com", card[2]
    assert_equal "Click “Next”", card[3]
    assert_equal "Ends in Notes", card[4]
    card.each { |line| refute_match(/[\u202E\u200B\n]/, line) }
    assert_includes card[2], "\\u{202E}"
    assert_includes card[2], "⏎"
  end

  def test_clicks_allow_only_left_right_and_one_or_two_and_wait_at_most_two_seconds
    notes = { app: "Notes", bundle: "com.apple.Notes", site: "" }
    %w[middle back].each do |button|
      assert_match(/button/, error([ran(click("Save", "button" => button), **notes)]))
    end
    [3, 0, "2"].each do |count|
      assert_match(/click count|twice/, error([ran(click("Save", "count" => count), **notes)]))
    end
    assert check([ran(click("Save", "count" => 2, "button" => "left", "wait" => 2), **notes)])
    [2.1, 3, -1, "2"].each do |wait|
      assert_match(/wait/, error([ran(click("Save", "wait" => wait), **notes)]))
    end
    good = check([ran(click("Save", "wait" => 2), **notes)])["routine"]
    [%w[wait 3], %w[count 3], %w[button middle]].each do |field, value|
      bad = JSON.parse(JSON.generate(good))
      bad["steps"][1]["step"][field] = value
      assert_raises(Wrangle::ReplaySteps::Invalid) { Wrangle::ReplaySteps.validate(bad) }
    end
  end

  def test_granted_are_the_exact_addresses_without_query_or_fragment
    query = ran({ "action" => "open", "url" => "https://example.org/?q=1" }, app: "Google Chrome",
                                                                             bundle: "com.google.Chrome", site: "")
    fragment = ran({ "action" => "open", "url" => "https://example.org/#top" }, app: "Firefox",
                                                                                bundle: "org.mozilla.firefox", site: "")
    routine = check([ran({ "action" => "open", "url" => "https://github.com/settings/billing" }, site: ""),
                     query, fragment])["routine"]
    assert_equal ["https://github.com/settings/billing"], Wrangle::ReplaySteps.granted(routine)
  end

  def test_replay_check_command_reads_one_object_and_writes_one_object
    input = { "name" => "go to billing", "request" => "Open billing",
              "ran" => [ran({ "action" => "open", "url" => "https://github.com/settings/billing" }, site: "")],
              "end" => ending }
    out, status = Open3.capture2(RbConfig.ruby, Wrangle::AgentCommand::EXE, "replay-check",
                                 stdin_data: JSON.generate(input))
    assert_predicate status, :success?
    result = JSON.parse(out)
    assert_equal ["Open https://github.com/settings/billing"], result["card"]
    out, status = Open3.capture2(RbConfig.ruby, Wrangle::AgentCommand::EXE, "replay-check",
                                 stdin_data: JSON.generate(input.merge("name" => "next tab")))
    assert_predicate status, :success?
    assert_match(/already does/, JSON.parse(out)["error"])
  end
end
