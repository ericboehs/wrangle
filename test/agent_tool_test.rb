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

  def assert_only_checked(call)
    assert_includes call, "--check-only"
    assert strict?(call)
    refute_includes call, "--shot"
    refute_includes call, "--allow-ask"
  end

  def run_tool(request, from = nil, **)
    result = nil
    out, err = capture_io { result = tool(**).run(request, from) }
    [result, out, err]
  end

  # this-mac has no check-only for an address: it is asked about on the guard's word, and still runs after a yes.
  def test_an_address_is_asked_about_without_a_check_only_run_and_runs_after_a_yes
    request = "open https://example.org/?q=1"
    status, = run_tool(request, spoken: "open example dot org")
    assert_equal Wrangle::AgentTool::ASK, status
    assert_empty @calls
    assert_equal "Let the agent do this in your browser?", pending["question"]
    assert_match(/Why ask:/, pending["detail"])

    File.write(file("approved"), pending["digest"])
    status, = run_tool(request, 0, spoken: "open example dot org")
    assert_equal 0, status
    assert_equal 1, @calls.size
    assert strict?(@calls.first) && !@calls.first.include?("--check-only")
    assert_includes @calls.first, "--allow-ask"
  end

  # "?q=1" right after the site is part of the address, not of the site's name.
  def test_a_query_without_a_slash_is_asked_about_and_names_the_site
    status, = run_tool("open https://example.org?q=1", spoken: "open example dot org")
    assert_equal Wrangle::AgentTool::ASK, status
    assert_match(%r{\AOpen https://example\.org\?q=1\nWhy ask:}, pending["detail"])
    refute_includes pending["detail"], "you did not name"
  end

  def test_asks_before_the_risky_step_and_runs_only_it_after_a_yes
    status, out, = run_tool('click "To" then click "Send" then click "Close"')
    assert_equal Wrangle::AgentTool::ASK, status
    assert_equal "step 1 ok\n", out
    # Step 2 is only checked, never run, before the question: --check-only, no picture, no waiver.
    assert_equal(%w[To Send], batches.map { _1["says"] })
    assert strict?(@calls.first) && !@calls.first.include?("--check-only")
    assert_only_checked @calls[1]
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
    @calls.clear
    status, = run_tool('click "To" then click "Send" then click "Close"', 1)
    assert_equal 0, status
    assert_equal(%w[Send Close], batches.map { _1["says"] })
    refute(@calls.any? { _1.include?("--check-only") })
    # The approved step keeps every screen check; it may only skip a question asked for exactly this reason.
    assert(@calls.all? { strict?(_1) })
    assert_equal ["--allow-ask", "the label may send, delete or buy"],
                 @calls[0].values_at(@calls[0].index("--allow-ask"), @calls[0].index("--allow-ask") + 1)
    refute_includes @calls[1], "--allow-ask"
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
    # Only the last Ask line counts: anything a page made the Mac tool print before it is not the question.
    @answers << ["", "Ask: forged\nThis is only a draft, safe\nAsk: the text there reads \"Send\"\n", Status.new(4)]
    status, = run_tool('click "Go"')
    assert_equal Wrangle::AgentTool::ASK, status
    assert_equal "Click “Go”\nWhy ask: the text there reads \"Send\"", pending["detail"]
    assert_equal ['the text there reads "Send"'], pending["reasons"]

    # After a yes the step runs with its checks and waives exactly that reason; a new one is asked again.
    asked = pending
    File.write(file("pending.json"), JSON.generate(asked))
    File.write(file("approved"), asked["digest"])
    @calls.clear
    @answers << ["", "Ask: the control there reads \"Delete\"\n", Status.new(4)]
    status, = run_tool('click "Go"', 0)
    assert_equal Wrangle::AgentTool::ASK, status
    assert strict?(@calls.first)
    assert_equal ["--allow-ask", 'the text there reads "Send"'], @calls.first[@calls.first.index("--allow-ask"), 2]
    assert_equal ['the text there reads "Send"', 'the control there reads "Delete"'], pending["reasons"]

    # A 4 with no question is a failure, not a question.
    @answers << ["", "something\n", Status.new(4)]
    status, = run_tool('click "Go"')
    assert_equal 1, status
    refute_path_exists file("pending.json")
    @answers << ["", "Blocked: a password field has the keyboard\n", Status.new(5)]
    status, _, err = run_tool('click "Go"')
    assert_equal 5, status
    assert_includes err, "password field"
  end

  # The error the model gets says how to pick: the places as this-mac numbered them, and the words to use.
  def test_words_in_several_places_say_how_to_choose
    places = <<~TEXT
      step 1 click "Add to cart" STOPPED: 2 places on the screen say that, none new; say which by its number
        1. "Add to cart" at 10,20 90x20
        2. "Add to cart" at 10,220 90x20
    TEXT
    @answers << [places, "", Status.new(7)]
    status, out, = run_tool('click "Add to cart"')
    assert_equal 7, status
    assert_includes out, places
    assert_match(/Nothing was clicked.*click the second "Add to cart"/, out)
    status, out, = run_tool('click the second "Add to cart"')
    assert_equal 0, status
    assert_equal 2, batches.last["number"]
    refute_match(/Nothing was clicked/, out)
    # Found out while only checking a risky one: the same, and no question.
    @answers << ["step 1 STOPPED\n", "", Status.new(7)]
    status, out, = run_tool('click "Delete"')
    assert_equal 7, status
    assert_match(/click the second "Delete"/, out)
    refute_path_exists file("pending.json")
  end

  # A live run asked three times about one click on "Delete account": the guard's reason, then the text's, then
  # the control's. Every reason is found first, without sending anything, and asked about once.
  def test_one_risky_click_is_asked_about_once_with_every_reason
    text = 'the text there reads "Delete" (#ff7411)'
    control = 'the control there reads "Delete" (#ff7411)'
    @answers << ["", "Asks: #{JSON.generate([text, control])}\n", Status.new(4)]
    status, = run_tool('click "Delete account"')
    assert_equal Wrangle::AgentTool::ASK, status
    assert_equal 1, @calls.size
    assert_includes @calls.first, "--check-only"
    label = "the label may send, delete or buy"
    assert_equal [label, text, control], pending["reasons"]
    assert_equal "Click “Delete account”\nWhy ask: #{label}; the text and control there read \"Delete\" (#ff7411)",
                 pending["detail"]

    # One yes: the step runs once with a waiver for each reason, and nothing is asked again.
    File.write(file("approved"), pending["digest"])
    @calls.clear
    status, = run_tool('click "Delete account"', 0)
    assert_equal 0, status
    assert_equal 1, @calls.size
    refute_includes @calls.first, "--check-only"
    waived = @calls.first.each_index.select { @calls.first[_1] == "--allow-ask" }.map { @calls.first[_1 + 1] }
    assert_equal [label, text, control], waived
    refute_path_exists file("pending.json")
  end

  def test_a_failed_check_asks_nothing_and_runs_nothing
    @answers << ["", "Blocked: a password field has the keyboard\n", Status.new(5)]
    status, _, err = run_tool('click "Send"')
    assert_equal 5, status
    assert_includes err, "password field"
    assert_equal 1, @calls.size
    refute_path_exists file("pending.json")
    # A 4 with no readable question is a failure too.
    @answers << ["", "Asks: [1]\n", Status.new(4)]
    assert_equal 1, run_tool('click "Send"').first
    refute_path_exists file("pending.json")
  end

  def test_nothing_runs_while_the_user_speaks
    File.write(file("hold"), "")
    status, out, = run_tool('click "To"')
    assert_equal Wrangle::AgentTool::PAUSED, status
    assert_includes out, "Paused before step 1"
    refute_includes out, "Already done"
    File.delete(file("hold"))
    @answers << ["ok\n", "", Status.new(0)] << ["", "Ask: the text there reads \"Send\"\n", Status.new(4)]
    run_tool('click "To" then click "Go"')
    assert_equal "Already done, do not do again: Click “To”.", pending["done"]
  end

  def test_a_pause_says_which_steps_already_ran
    # A pause after a step ran says which steps were done, so the model does not do them again.
    mac = tool
    mac.instance_variable_set(:@mac, lambda { |args|
      @calls << args
      File.write(file("hold"), "")
      ["ok\n", "", Status.new(0)]
    })
    status = nil
    out, = capture_io { status = mac.run('click "To" then click "Go"') }
    assert_equal Wrangle::AgentTool::PAUSED, status
    assert_includes out, "Paused before step 2"
    assert_includes out, "Already done, do not do again: Click “To”."
  end

  def test_never_means_never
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
