# frozen_string_literal: true

require "test_helper"

class AgentModelsTest < Minitest::Test
  def setup
    super
    @rules = Wrangle::AgentModels.new("agent" => {
                                        "model" => "sample/quick",
                                        "unknown_site" => "sample/unknown",
                                        "rules" => [{ "apps" => ["Example Writer", "com.example.editor"],
                                                      "sites" => ["example.com"], "words" => ["orchid"],
                                                      "model" => "sample/private" },
                                                    { "words" => ["read"], "model" => "sample/second" }]
                                      })
  end

  def test_picker_keeps_explicit_names_and_adds_implicit_models_once
    models = Wrangle::AgentModels.new("agent" => {
                                        "models" => [{ "name" => "Swift Bird", "model" => "sample/quick" },
                                                     { "model" => "sample/long" }],
                                        "model" => "sample/quick", "unknown_site" => "sample/private",
                                        "rules" => [{ "apps" => ["Editor"], "model" => "sample/private" }]
                                      })
    assert_equal({ "sample/quick" => "Swift Bird", "sample/long" => "long", "sample/private" => "private" },
                 models.choices)
    assert_empty Wrangle::AgentModels.new({}).choices
  end

  def test_picker_rejects_bad_entries_and_ambiguous_names
    entry = { "name" => "Blue", "model" => "sample/one" }
    [nil, {}, [nil], [entry.merge("name" => "")], [entry.merge("name" => "Automatic")],
     [entry.merge("model" => "bad")], [entry.merge("extra" => true)],
     [entry, { "name" => "BLUE", "model" => "sample/two" }],
     Array.new(10) { |i| { "model" => "sample/#{i}" } }].each do |list|
      error = assert_raises(Wrangle::DriverError) { Wrangle::AgentModels.new("agent" => { "models" => list }) }
      assert_includes error.message, "agent.models"
    end
  end

  def test_order_and_boundaries
    assert_equal "sample/private", @rules.match(["example writer", ""], "read")
    assert_equal "sample/private", @rules.match(%w[Other com.example.Editor], "")
    assert_equal "sample/private", @rules.match(%w[Other id], "Read Orchid!")
    assert_equal "sample/second", @rules.match(%w[Other id], "read orchids")
    assert_nil @rules.match(%w[Other id], "reread orchids")
  end

  def test_browser
    front = ["browser", ""]
    %w[example.com app.example.com.].each { assert_equal "sample/private", @rules.match(front, "", site: _1) }
    %w[notexample.com example.com.other].each { assert_nil @rules.match(front, "", site: _1) }
    assert_equal "sample/unknown", @rules.match(front, "", site: "")
  end

  def test_site_rules_need_an_explicit_unreadable_destination
    error = assert_raises(Wrangle::DriverError) do
      Wrangle::AgentModels.new("agent" => { "rules" => [{ "model" => "sample/private", "sites" => ["example.com"] }] })
    end
    assert_includes error.message, "unknown_site"
  end

  def test_unrelated_apps_are_not_browsers
    ["Zen Timer", "Arc Studio", "Dia Editor", "Chrome Remote Desktop"].each do |name|
      refute Wrangle::AgentSite.browser?(name, "")
      refute Wrangle::AgentSite.browser?(name, "com.google.ChromeRemoteDesktop")
    end
    refute Wrangle::AgentSite.browser?("Safari", "demo.editor")
    assert Wrangle::AgentSite.browser?("Safari", "")
  end

  def test_browser_families
    %w[com.google.Chrome.beta com.apple.Safari.WebApp.demo com.google.Chrome.app.demo
       org.mozilla.firefoxdeveloperedition com.duckduckgo.macos.browser com.microsoft.edgemac.Dev
       com.operasoftware.OperaGX com.operasoftware.OperaDeveloper com.operasoftware.OperaNext
       com.vivaldi.VivaldiSnapshot org.mozilla.nightly].each do |id|
      assert_equal "sample/private", @rules.match(["Viewer", id], "", site: "example.com"), id
    end
  end

  def test_composed_and_decomposed_names_and_words
    models = Wrangle::AgentModels.new("agent" => { "rules" => [{ "model" => "sample/private", "apps" => ["Café"],
                                                                 "words" => ["Cafe\u0301"] }] })
    assert_equal "sample/private", models.match(%w[Café id], "")
    assert_equal "sample/private", models.match(%w[Other id], "read Café")
  end

  def test_linked_settings_are_refused
    Dir.mktmpdir do |dir|
      file = File.join(dir, "settings")
      File.write(file, "{}", perm: 0o600)
      File.symlink(file, File.join(dir, "voice.json"))
      assert_raises(Wrangle::DriverError) { Wrangle::AgentModels.load(dir) }
    end
  end

  def test_open_is_not_an_unreadable_site_and_a_known_rule_supersedes_unknown
    session = Wrangle::AgentSession.new
    session.instance_variable_set(:@models, @rules)
    front = ["Browser", ""]
    session.send(:route_for, front, "", site: :opening)
    assert_nil session.instance_variable_get(:@restricted)
    session.send(:route_for, front, "", site: "")
    assert_equal "sample/unknown", session.instance_variable_get(:@restricted)
    session.send(:route_for, front, "", site: "example.com")
    session.send(:route_for, front, "", site: "")
    session.send(:route_for, front, "", site: "other.test")
    assert_equal "sample/private", session.instance_variable_get(:@restricted)
  end

  def test_route_for_refuses_an_empty_front
    session = Wrangle::AgentSession.new
    session.instance_variable_set(:@models, @rules)
    error = assert_raises(Wrangle::DriverError) { session.send(:route_for, [], "") }
    assert_includes error.message, "front app is unknown"
  end

  def test_settings_fail_closed
    Dir.mktmpdir do |dir|
      path = File.join(dir, "voice.json")
      assert_nil Wrangle::AgentModels.load(dir).model
      ['{"agent":{},"agent":{}}', '{"extra":1}', '{"agent":{"model":""}}',
       '{"agent":{"rules":[{"model":"test/test"}]}}', "{", " " * 33_000].each do |text|
        File.write(path, text, perm: 0o600)
        assert_raises(Wrangle::DriverError) { Wrangle::AgentModels.load(dir) }
      end
      File.write(path, "{}")
      File.chmod(0o644, path)
      assert_raises(Wrangle::DriverError) { Wrangle::AgentModels.load(dir) }
    end
  end
end
