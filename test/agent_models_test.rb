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

  def test_order_and_boundaries
    assert_equal "sample/private", @rules.match(["example writer", ""], "read")
    assert_equal "sample/private", @rules.match(%w[Other com.example.Editor], "")
    assert_equal "sample/private", @rules.match(%w[Other id], "Read Orchid!")
    assert_equal "sample/second", @rules.match(%w[Other id], "read orchids")
    assert_nil @rules.match(%w[Other id], "reread orchids")
  end

  def test_browser
    front = %w[browser demo.browser]
    %w[example.com app.example.com.].each { assert_equal "sample/private", @rules.match(front, "", site: _1) }
    %w[notexample.com example.com.other].each { assert_nil @rules.match(front, "", site: _1) }
    assert_equal "sample/unknown", @rules.match(front, "", site: "")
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
