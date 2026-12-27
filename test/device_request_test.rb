# frozen_string_literal: true

require "test_helper"
require "open3"

class DeviceRequestTest < Minitest::Test
  Target = Wrangle::DeviceRequest
  MINI = "Wrangle can’t use the iPhone mini yet."

  def test_speech_table
    expected = nil
    rows = {}
    File.foreach(File.join(__dir__, "fixtures/phone_words.txt"), chomp: true) do |text|
      if text.start_with?("[")
        expected = text[1...-1].to_sym
        next
      end
      rows[text] = expected
      assert_equal expected, Target.read(text)&.device || :ordinary, text
    end
    assert_equal({ mini: 164, ambiguous: 16, other: 12, ordinary: 145 }, rows.values.tally)
  end

  def test_names_and_quoted_text_arent_addresses
    assert_nil Target.read("Open the file called On my iPhone mini")
    assert_nil Target.read("Click the tab named On my iPhone mini")
    assert_nil Target.read('Open "On my iPhone mini"')
    assert_equal "Tap What Is", Target.read("Tap What Is on my iPhone mini").request
    assert_equal "go home then read the screen", Target.read("go home then what's on my iPhone mini").request
    assert_equal :mini, Target.read("Awesome, on my iPhone mini, open Mail").device
  end

  def test_handoff_keeps_the_request_not_the_address
    assert_equal Target.new(:mini, "open Settings and tap General", :prefix),
                 Target.read("Um, on my iPhone, mini, open Settings and tap General.")
    assert_equal Target.new(:mini, "Type “A and B” into Title", :suffix),
                 Target.read("Type “A and B” into Title on the I phone 13 mini")
    assert_equal "read the screen", Target.read("What’s on my iPhone mini?").request
    assert_equal Target.new(:mini, "", :switch), Target.read("Switch to my iPhone mini")
    assert_equal Target.new(:mac, "", :switch), Target.read("Back to my Mac.")
    assert_equal :mac, Target.read("use my Mac").device
    assert_nil Target.read("\xFF".b)
  end

  def cli(*)
    output, status = Open3.capture2e(RbConfig.ruby, "--disable-gems", Wrangle::AgentCommand::EXE, *)
    [output.strip, status.exitstatus]
  end

  def test_before_any_preview_or_fallback
    assert_equal [MINI, 12], cli("do", "On my iPhone mini, open example.org", "--here", "--dry-run")
    assert_equal ['Say "on my iPhone mini".', 12], cli("do", "Open Settings on my phone", "--dry-run")
    assert_equal ["Only the iPhone mini can be used.", 12], cli("do", "On my iPad, click Save", "--dry-run")
    assert_equal [MINI, 12], cli("do", "Use my iPhone mini", "--dry-run")
  end

  def test_voice_checks_without_planning_and_can_supply_the_first_half
    assert_equal ["", 0], cli("__device", "Click iPhone mini")
    prefix = "On my iPhone mini,"
    output, status = cli("__device", prefix)
    assert_equal 12, status
    assert_equal({ "message" => MINI, "waiting" => true, "mac" => false }, JSON.parse(output))
    output, status = cli("__device", "open Settings", prefix)
    assert_equal 12, status
    assert_equal({ "message" => MINI, "waiting" => false, "mac" => false }, JSON.parse(output))
  end

  def test_fillers_leave_the_prefix_waiting
    ["um", "please", "uh, please", "thanks, please"].each do |tail|
      output, status = cli("__device", "On my iPhone mini, #{tail}")
      assert_equal 12, status
      assert JSON.parse(output).fetch("waiting"), tail
    end
  end

  def test_explicit_mac_overrides_prefix_but_never_hides_a_phone_request
    %w[my the].each do |article|
      output, status = cli("__device", "On #{article} Mac, open Mail", "On my iPhone mini")
      assert_equal 12, status
      assert_equal "open Mail", JSON.parse(output).fetch("request")
    end
    output, = cli("__device", "On my Mac, open Mail. On my iPhone mini, tap Done")
    assert_equal MINI, JSON.parse(output).fetch("message")
  end

  def test_unclear_search_asks_for_the_address_first
    text = "Search for cats on my iPhone mini"
    assert_equal ['Say "On my iPhone mini, search for cats".', 12], cli("do", text, "--dry-run")
    assert_equal MINI, Target.read("On my iPhone mini, search for cats").message
  end

  def test_only_strip_a_plain_mac_address
    ["On the Mac App Store page, click Get", "On the Mac tab, click Delete"].each do |text|
      assert_equal ["", 0], cli("__device", text)
    end
    ["On my Mac Studio", "On my Mac mini", "On my MacBook"].each do |model|
      text = "#{model}, open Mail"
      output, = cli("__device", text, "On my iPhone mini")
      assert_equal text, JSON.parse(output).fetch("request")
    end
    ["On my Mac open Mail", "And, on my Mac, open Mail", "Um, on my Mac, open Mail"].each do |text|
      output, = cli("__device", text, "On my iPhone mini")
      assert_equal "open Mail", JSON.parse(output).fetch("request")
    end
  end

  def test_agent_refuses_before_pinning_or_starting_pi
    command = Wrangle::AgentCommand.new(front: -> { flunk "pinned a Mac app" })
    out, err = capture_io { assert_equal 12, command.run(["On my iPhone mini, tap Save", "--protocol"]) }
    assert_empty err
    assert_equal({ "type" => "failed", "text" => MINI }, JSON.parse(out))
    _, err = capture_io { assert_equal 12, command.run(["Go home on my iPhone mini"]) }
    assert_equal MINI, err.strip
  end
end
