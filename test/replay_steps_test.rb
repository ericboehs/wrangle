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

  def test_unknown_fields_are_dropped_by_the_explicit_list_for_each_action
    result = check([
                     ran(click("Save", "evil" => 1, "number" => nil)),
                     ran({ "action" => "key", "key" => "super+a", "wait" => 0.2, "other" => true }),
                     ran({ "action" => "type", "text" => "hi", "junk" => 1 }, app: "Notes", bundle: "com.apple.Notes",
                                                                              site: "")
                   ])
    steps = result["routine"]["steps"].map { _1["step"] }
    assert_equal(%w[open click key type], steps.map { _1["action"] })
    assert_equal({ "action" => "click", "says" => "Save", "wait" => 0.2 }, steps[1])
    assert_equal({ "action" => "key", "key" => "super+a", "wait" => 0.2 }, steps[2])
    assert_equal({ "action" => "type", "text" => "hi" }, steps[3])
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
    assert_equal ["the agent wrote this"], result["left_out"]
    assert_equal(%w[open click], result["routine"]["steps"].map { _1["step"]["action"] })
    assert_equal "Compose", result["routine"]["steps"].last["step"]["says"]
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
