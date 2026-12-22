# frozen_string_literal: true

require "test_helper"

# The steps of one act call, one at a time, with questions in between. No Mac: the Mac tool is a stand-in.
class AgentToolTest < Minitest::Test
  Status = Struct.new(:exitstatus) do
    def success? = exitstatus.zero?
  end

  def setup
    super
    @dir = Dir.mktmpdir
    @pins = File.join(@dir, "pins")
    Wrangle::AgentGuard.pin(@pins, "Mail", "com.apple.mail")
    @calls = []
    @answers = []
  end

  def teardown
    FileUtils.remove_entry(@dir)
    super
  end

  def tool(front: %w[Mail com.apple.mail], spoken: "write to bob")
    guard = lambda {
      Wrangle::AgentGuard.new(front:, spoken:, pins: @pins, browser: -> { %w[Safari com.apple.Safari] }, asks: true)
    }
    Wrangle::AgentTool.new(dir: @dir, shot: File.join(@dir, "screen.jpg"), guard:, mac: lambda { |args|
      @calls << args
      @answers.shift || ["step 1 ok\n", "", Status.new(0)]
    })
  end

  def file(name) = File.join(@dir, name)
  def pending = JSON.parse(File.read(file("pending.json")))
  def batches = @calls.map { JSON.parse(_1[_1.index("--batch") + 1]).first }
  def strict?(call) = call.include?("--refuse-text")

  def run_tool(request, from = nil, **)
    result = nil
    out, err = capture_io { result = tool(**).run(request, from) }
    [result, out, err]
  end

  def test_asks_before_the_risky_step_and_runs_only_it_after_a_yes
    status, out, = run_tool('click "To" then click "Send" then click "Close"')
    assert_equal Wrangle::AgentTool::ASK, status
    assert_equal "step 1 ok\n", out
    assert_equal [{ "action" => "click", "says" => "To", "wait" => 0.2 }], batches
    assert strict?(@calls.first)
    assert_equal 1, pending["from"]
    assert_equal "Let the agent do this in Mail?", pending["question"]
    assert_match(/\AClick “Send”\nWhy ask: the label may send/, pending["detail"])

    # pi's yes alone is nothing: only `wrangle agent` writes the approval, for that digest.
    asked = pending
    status, _, err = run_tool('click "To" then click "Send" then click "Close"', 1)
    assert_equal 2, status
    assert_includes err, "the screen changed"
    refute_path_exists file("pending.json")

    File.write(file("pending.json"), JSON.generate(asked))
    File.write(file("approved"), asked["digest"])
    status, = run_tool('click "To" then click "Send" then click "Close"', 1)
    assert_equal 0, status
    assert_equal(%w[To Send Close], batches.map { _1["says"] })
    # The approved step goes without the screen checks, as a confirmed voice command does; the next has them again.
    refute strict?(@calls[1])
    assert strict?(@calls[2])
    assert(@calls.all? { _1.include?("--require-front") })
    refute_path_exists file("approved")

    # Used once: the same resume again has nothing to go on.
    status, _, err = run_tool('click "To" then click "Send" then click "Close"', 1)
    assert_equal 2, status
    assert_includes err, "nothing was asked"
  end

  # The approval is bound to the step, its place, the apps and a nonce: nothing else can use it.
  def test_an_approval_covers_exactly_the_step_asked_about
    run_tool('click "Send"')
    asked = pending
    [['click "Delete"', 0, {}], ['click "Send"', 0, { front: %w[Mail com.apple.other] }],
     ['click "Sender" then click "Send"', 1, {}]].each do |request, from, options|
      File.write(file("pending.json"), JSON.generate(asked.merge("from" => from)))
      File.write(file("approved"), asked["digest"])
      @calls.clear
      status, _, err = run_tool(request, from, **options)
      assert_equal 2, status, request
      assert_match(/screen changed|came to the front/, err)
      assert_empty @calls
    end
    # A new call clears any leftover yes.
    File.write(file("pending.json"), JSON.generate(asked))
    File.write(file("approved"), asked["digest"])
    assert_equal Wrangle::AgentTool::ASK, run_tool('click "Send"').first
    refute_path_exists file("approved")
    refute_equal asked["nonce"], pending["nonce"]
  end

  def test_a_risky_label_the_mac_tool_finds_is_asked_about_too
    @answers << ["", "Ask: the text there reads \"Send now\"\n", Status.new(4)]
    status, = run_tool('click "Go"')
    assert_equal Wrangle::AgentTool::ASK, status
    assert_includes pending["detail"], "Why ask: the text there reads \"Send now\""
    @answers << ["", "Blocked: a password field has the keyboard\n", Status.new(5)]
    status, _, err = run_tool('click "Go"')
    assert_equal 5, status
    assert_includes err, "password field"
  end

  def test_nothing_runs_while_the_user_speaks_and_never_means_never
    File.write(file("hold"), "")
    status, out, = run_tool('click "To"')
    assert_equal Wrangle::AgentTool::PAUSED, status
    assert_includes out, "Paused before step 1"
    File.delete(file("hold"))
    ["open Terminal", "press cmd+space", "open file:///etc/passwd", 'click "To" then open 1Password'].each do |request|
      status, _, err = run_tool(request)
      assert_equal 2, status, request
      assert_includes err, "Blocked"
    end
    status, _, err = run_tool("type x", front: %w[Terminal com.apple.Terminal])
    assert_equal 2, status
    assert_includes err, "Blocked"
    assert_empty @calls
    status, _, err = run_tool("type #{"word " * 120}", spoken: "word " * 120)
    assert_equal 0, status, err
    status, _, err = run_tool("type #{"word " * 120}")
    assert_equal 2, status
    assert_includes err, "too long to show"
  end
end
