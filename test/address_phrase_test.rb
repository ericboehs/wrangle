# frozen_string_literal: true

require_relative "test_helper"
require "wrangle/instant"
require "wrangle/agent_guard"

class AddressPhraseTest < Minitest::Test
  def here(words) = Wrangle::Instant.new(here: true).steps(words)

  def test_address_is_one_local_step
    ["Okay, go to the URL bar and just type hacky, H-A-C-K-I.", "type hacki in the address bar",
     "please type H-A-C-K-I in the URL bar", "type hacky in the address bar, H-A-C-K-I"].each do |words|
      assert_equal [{ "action" => "address", "text" => "hacki" }], here(words)
    end
    assert_equal [{ "action" => "address", "text" => "Mixed Case", "enter" => true }],
                 here("type Mixed Case in the address bar and press enter")
    ["go to", "open", "focus"].each do |verb|
      assert_equal [{ "action" => "address" }], here("#{verb} the address bar, please.")
    end
  end

  def test_spelling_and_enter_variants
    ["vitamin a b c", "made in the u s a"].each do |text|
      assert_equal text, here("type #{text} in the address bar").first["text"]
    end
    ["and hit enter", "then press enter", "and press return"].each do |ending|
      assert_equal [{ "action" => "address", "text" => "hacki", "enter" => true }],
                   here("type hacky, H. A. C. K. I. in the address bar #{ending}")
    end
    assert_equal "hacki", here("type H. A. C. K. I. in the URL bar").first["text"]
  end

  def test_spoken_site_is_checked_as_an_app_first
    planner = Wrangle::Instant.new(here: true)
    assert_equal [{ "action" => "open", "app" => "YouTube" }], planner.steps("open YouTube", by_sound: true)
  end

  def test_bad_address_never_falls_back_to_plain_typing
    ["JaVaScript:alert(1)", "data:text/plain,hello", "file:///tmp/a", "a\nb", "java script:foo"].each do |bad|
      assert_raises(Wrangle::Instant::Never) { here("type #{bad} in the address bar") }
    end
    assert_raises(Wrangle::Instant::Never) { here("go to the URL bar and type cats then click Save") }
    assert_equal "type", here('type "in the address bar"').first["action"]
  end

  def test_the_agent_can_open_a_named_site_but_not_type_in_the_bar
    guard = Wrangle::AgentGuard.new(front: "Safari", run: nil, spoken: "Open Hacker News")
    assert_equal "https://news.ycombinator.com", guard.checked("open Hacker News").first.step["url"]
    error = assert_raises(Wrangle::AgentGuard::Refused) { guard.checked("type cats in the URL bar") }
    assert_includes error.message, "type WORDS in the address bar"
  end

  def test_only_open_can_relax_the_typing_block
    guard = Wrangle::AgentGuard
    %w[terminal com.apple.terminal].each do |name|
      assert_includes guard::TERMINALS, name
      refute_includes guard::BLOCKED, name
    end
    %w[xcode code com.apple.dt.xcode].each do |name|
      assert_includes guard::BLOCKED, name
      refute_includes guard::BLOCKED_OPEN, name
    end
    protected_apps = ["automator", "shortcuts", "script editor", "system settings", "app store", "alfred"]
    (guard::STORES + protected_apps).each do |name|
      assert_includes guard::BLOCKED_OPEN, name
    end
    assert_includes guard::BLOCKED_FAMILIES, "com.microsoft.vscode"
    refute_includes guard::OPEN_BLOCK_PREFIXES, "com.microsoft.vscode"
    assert_includes guard::OPEN_BLOCK_PREFIXES, "com.stairways.keyboardmaestro"
  end

  def test_site_names
    Wrangle::AgentGuard::SITES.each do |name, hosts|
      assert_equal [{ "action" => "open", "url" => "https://#{hosts.first}" }], here("open #{name.upcase}")
    end
    assert_equal "https://news.ycombinator.com", here("Open Hacker News.").first["url"]
    assert_equal "News", here("open News").first["app"]
    assert_equal "Amazon", here("launch Amazon").first["app"]
  end
end
