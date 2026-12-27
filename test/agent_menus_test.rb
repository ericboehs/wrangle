# frozen_string_literal: true

require "test_helper"

class AgentMenusTest < Minitest::Test
  Status = Struct.new(:exitstatus) do
    def success? = exitstatus.zero?
  end
  ROSE = "right click on Rose and close the session"

  def setup
    super
    @run = Wrangle::AgentRun.new(pins: [%w[Botsun com.boehs.botsun]])
    @calls = []
    @answers = []
  end

  def guard(spoken, front: %w[Botsun com.boehs.botsun])
    Wrangle::AgentGuard.new(front:, spoken:, run: @run, browser: -> { flunk "no browser" }, asks: true)
  end

  def tool(spoken)
    Wrangle::AgentTool.new(run: @run, shot: "/run/screen.jpg", guard: -> { guard(spoken) }, mac: lambda { |args|
      @calls << args
      @answers.shift || ["step 1 ok\n", "", Status.new(0)]
    })
  end

  def act(request, spoken, from = nil)
    result = nil
    capture_io { result = tool(spoken).run(request, from) }
    result
  end

  def pick(*path) = "it picks #{path.map { %("#{_1}") }.join(" > ")} in a menu (#a1b2c3)"
  def asks(*reasons) = ["", "Asks: #{JSON.generate(reasons)}\n", Status.new(4)]
  def waived = @calls.map { |call| call.each_cons(2).filter_map { |flag, value| value if flag == "--allow-ask" } }

  def named?(item, spoken, front: %w[Botsun com.boehs.botsun], selected: false)
    checked = Wrangle::AgentGuard::Checked.new(step: {}, asks: [], app: front.first, bundle: front.last, selected:)
    guard(spoken, front:).names_pick?(pick(*item), checked)
  end

  def test_the_users_own_words_name_an_item
    [["Close Session", ROSE], ["Close Session…", ROSE], ["Rename", "right click Rose then rename it to Lily"],
     ["Duplicate", "right click on Rose and duplicate it"], ["Close", "right click Rose and close it"],
     ["Pin", "right-click Rose, then choose pin"], [["Move To", "Work"], "right click it and move it to work"],
     ["Open in New Tab", "right click the link and open it in a new tab"],
     ["Duplicate", "right click Rose and pick duplicate"], ["Close Session", "#{ROSE} please"],
     ["Rename", "#{ROSE}\nactually rename it"]].each do |item, spoken|
      assert named?(item, spoken), "#{item} by #{spoken}"
    end
  end

  def test_what_the_user_did_not_plainly_name_is_asked_about
    [["Duplicate", "right click on Rose and close the duplicate session"], ["Close", ROSE],
     ["Close All Sessions", ROSE],
     ["Archive Chat", ROSE], ["Rose", "right click on Rose"], ["Close Session", "right click on close session"],
     ["Close Session", "right click on Rose but don't close the session"],
     ["Close Session", "#{ROSE}\nactually rename it"], ["Close Session", "rename it before I close the session"],
     ["Close Session", "is there a close session option"],
     ["Close Session", "right click it and rename it to close session"],
     ["Close Session", "what does close session do"], ["Close Session", ""], [["Work", "Close Session"], ROSE],
     ["Close \\\"Session\\\"", ROSE], ["", ROSE]].each do |item, spoken|
      refute named?(item, spoken), "#{item} by #{spoken}"
    end
  end

  def test_risky_items_are_asked_about_also_when_named
    ["Delete Session", "Move to Trash", "Send Again", "Share", "Services", "Eject", "Archive", "Quit", "Clear History",
     "Resend", "Mark as Spam", "Block Sender", "Log Off", "Run Script", "Drop Table"]
      .each { |item| refute named?(item, "right click on Rose and #{item.downcase}"), item }
    refute named?(%w[Share Mail], "right click it, share, mail")
    refute named?(["Move to", "Bin"], "right click it and move it to the bin")
    finder = %w[Finder com.apple.finder]
    refute named?("Get Info", "right click it and get info", front: finder)
    refute named?("Move to Bin", "right click it and move to bin", front: finder)
    refute named?("Delete", "delete that note", front: %w[Notes com.apple.Notes])
    assert named?("Rename", "right click it and rename it", front: finder)
  end

  def test_copy_cut_and_paste_go_by_the_rule_for_their_keys
    assert named?("Copy", "right click the word and copy it")
    refute named?("Copy", "right click the word")
    refute named?("Copy Link", "right click the link and copy it")
    assert named?("Copy Link", "right click it and copy the link")
    assert named?("Cut", "select budget, right click and cut it", selected: "text")
    refute named?("Cut", "select all, right click and cut it", selected: "all")
  end

  def test_only_the_fixed_form_is_ever_waived
    checked = Wrangle::AgentGuard::Checked.new(step: {}, asks: [], app: "Botsun", bundle: "", selected: false)
    ["it picks what starts with \"Close Session\" in a menu (#a1b2c3)", "#{pick("Close Session")} and more",
     "the text there reads \"Close Session\" (#a1b2c3)", "x\n#{pick("Close Session")}"].each do |reason|
      refute guard(ROSE).names_pick?(reason, checked), reason
    end
  end

  def test_a_named_item_is_picked_without_a_question_and_only_that_one
    @answers = [asks(pick("Close Session"))]
    assert_equal 0, act('click "Close Session"', ROSE)
    assert_equal [[], [pick("Close Session")]], waived
    assert_nil @run.pending
  end

  def test_another_item_there_by_then_is_asked_about
    @answers = [asks(pick("Close Session")), asks(pick("Delete Session"))]
    assert_equal 4, act('click "Close Session"', ROSE)
    assert_equal 2, @calls.size
    assert_includes @run.pending["reasons"], pick("Delete Session")
    assert_match(/picks "Delete Session" in a menu/, @run.pending["detail"])
  end

  def test_a_named_item_with_another_reason_beside_it_is_asked_about
    @answers = [asks(pick("Close Session"), "the text there reads \"Delete\" (#a1b2c3)")]
    assert_equal 4, act('click "Close Session"', ROSE)
    assert_equal 1, @calls.size
  end

  # The Mac tool's tag tells one menu from another that has the same item: the user may open that of another row.
  def test_a_yes_to_an_item_is_not_for_the_same_item_of_another_menu
    here = pick("Delete Session")
    there = here.sub("a1b2c3", "d4e5f6")
    @answers = [asks(here)]
    assert_equal 4, act('click "Delete Session"', ROSE)
    asked = @run.pending
    @run = Wrangle::AgentRun.new(pins: [%w[Botsun com.boehs.botsun]], pending: asked, approved: asked["digest"])
    @calls.clear
    @answers = [asks(there)]
    assert_equal 4, act('click "Delete Session"', ROSE, 0)
    assert_equal 1, @calls.size
    assert_equal ["the label may send, delete or buy", there], @run.pending["reasons"]
  end

  def test_nothing_is_picked_or_asked_while_the_user_speaks
    input, user = IO.pipe
    @run = Wrangle::AgentRun.new(pins: [%w[Botsun com.boehs.botsun]], input:)
    ["Close Session", "Pin"].each do |item|
      @calls.clear
      answer = asks(pick(item))
      mac = lambda { |args|
        @calls << args
        user.puts("hold", "corrected")
        answer
      }
      status = nil
      capture_io do
        status = Wrangle::AgentTool.new(run: @run, shot: "x", guard: -> { guard(ROSE) }, mac:).run(%(click "#{item}"))
      end
      assert_equal Wrangle::AgentTool::PAUSED, status
      assert_nil @run.pending
    end
  ensure
    [input, user].each(&:close)
  end

  def test_closed_menu_uses_exact_words_and_reads_the_window
    ["choose File > New Note", "choose New Note from the File menu", 'choose "File" > "New Note"'].each do |words|
      assert_equal 0, act(words, words)
      args = @calls.last
      assert_includes args, "--require-front"
      assert_includes args, "--shot"
      refute_includes args, "--said"
      assert_equal [{ "action" => "choose", "menu" => "File", "says" => "New Note" }],
                   JSON.parse(args.fetch(args.index("--batch") + 1))
    end
  end

  def test_risky_menu_item_is_first_checked_without_pressing
    @answers = [asks(pick("Edit", "Delete"))]
    assert_equal 4, act("choose Edit > Delete", "choose Edit > Delete")
    assert_includes @calls.first, "--check-only"
    assert_includes @run.pending["detail"], "Choose “Edit” > “Delete”"
    assert_includes @run.pending["reasons"], pick("Edit", "Delete")
  end

  def test_escape_that_closed_the_menu_ends_the_state
    @run.menu = true
    act("press escape", "press escape")
    assert @run.menu
    @answers = [["step 1 key Escape ok; the menu is closed\n", "", Status.new(0)]]
    act("press escape", "press escape")
    refute @run.menu
  end

  # A page draws its own menu, which nothing but the click before tells the Mac tool.
  def test_the_click_after_a_right_click_says_so_also_in_a_later_call
    assert_equal 0, act("right click Rose", ROSE)
    assert_equal 0, act("scroll down", ROSE)
    assert_equal 0, act('click "Close Session"', ROSE)
    assert_equal 0, act('click "Lily"', ROSE)
    assert_equal([false, false, true, false], @calls.map { _1.include?("--after-right-click") })
  end

  def test_a_right_click_that_never_happened_changes_nothing_and_a_failed_pick_keeps_it
    @answers = [["", "not there", Status.new(7)]]
    assert_equal 7, act("right click Rose", ROSE)
    refute @run.menu
    act("right click Rose", ROSE)
    @answers = [["", "changed", Status.new(5)]]
    act("click Pin", ROSE)
    assert @run.menu
  end

  def test_pointer_change_before_right_mouse_down_does_not_invent_a_menu
    refusal = ["", "what is under the pointer changed; nothing was clicked\n", Status.new(5)]
    @answers = [refusal, ["", "", Status.new(0)], ["", "lost connection", Status.new(5)], refusal]
    assert_equal 5, act("right click Rose", ROSE)
    refute @run.menu
    act("right click Lily", ROSE)
    refute_includes @calls.last, "--after-right-click"
    @run.menu = false
    act("right click Rose", ROSE)
    assert @run.menu
    act("right click Lily", ROSE)
    assert @run.menu
  end

  def test_the_state_goes_over_the_pipes_and_back
    report = StringIO.new
    run = Wrangle::AgentRun.new(report:)
    run.menu = true
    @run.learn(StringIO.new(report.string))
    assert_equal true, JSON.parse(@run.hand_over(held: false))["menu"]
  end

  def test_keys_that_could_pick_in_a_pages_menu_are_asked_about
    @run.menu = true
    ["press return", "press space", "type Rose"].each do |request|
      reasons = guard("press return, press space, type Rose").checked(request).first.asks
      assert_match(/menu a right click opened/, reasons.join, request)
    end
    assert_empty guard("press escape").checked("press escape").first.asks
  end

  def test_a_right_click_keeps_a_selection_and_a_risky_label_still_asks
    @run.selected = "all"
    checked = guard("cut it").checked("right click budget then click Cut")
    assert_equal %w[all all], checked.map(&:selected)
    assert_match(/replaces everything/, checked.last.asks.join)
    assert_match(/send, delete or buy/, guard("x").checked('right click "Delete"').first.asks.join)
  end

  def test_blocked_apps_stay_blocked
    assert_raises(Wrangle::AgentGuard::Refused) { guard(ROSE, front: ["Terminal", "com.apple.Terminal"]).checked("right click x") }
  end
end
