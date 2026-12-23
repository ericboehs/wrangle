# frozen_string_literal: true

require_relative "test_helper"

# Acting on a row of a list that is read only by its rows on screen: the real session server, driver
# and observation, over a helper that keeps a list of 300 messages the way Mail does.
class LongListSessionTest < Minitest::Test
  Message = Struct.new(:id, :label)

  class ListHelper
    PROCESS = "proc-42"
    attr_accessor :messages, :top, :extra, :before_execute
    attr_reader :selected

    def initialize
      @messages = Array.new(300) { |index| Message.new("row-#{index}", "Sender #{index} · Subject #{index}") }
      @top = 0
      @extra = {}
      @snapshots = 0
    end

    def displays = [{ "id" => "display-1", "bounds" => bounds }]

    def windows(**)
      [{ "id" => "w-1", "app_name" => "Mail", "bundle_id" => "com.example.mail", "pid" => 42,
         "process_instance" => PROCESS, "bounds" => bounds, "visible" => true }]
    end

    def snapshot(**)
      @snapshots += 1
      targets = {}
      rows = @messages[@top, 6].each_with_index.map { |message, place| row(message, @top + place, targets) }
      list = node("table", "messages", [], "0.0", targets)
             .merge("children" => rows, "children_count" => 294, "rows_off_screen" => 294)
      button = node("button", "Get Mail", ["PRESS"], "0.1", targets)
      { "snapshot_id" => "s#{@snapshots}", "complete" => false, "cut_short" => false, "window" => { "id" => "w-1" },
        "targets" => targets, "tree" => { "role" => "window", "children" => [list, button] } }.merge(@extra)
    end

    # Like the native helper: the row now in that place must be the one listed.
    def execute(target:, **)
      @before_execute&.call
      place = target["place"]
      if place && @messages[place].id != target["row_id"]
        raise Wrangle::DriverRefusal.new("stale_ref", "Another row is now in the listed row's place",
                                         delivery: "not_delivered")
      end
      @selected = place ? @messages[place].id : target["name"]
      { "dispatch" => "delivered" }
    end

    private

    def bounds = { "x" => 0, "y" => 0, "width" => 800, "height" => 600 }

    def row(message, place, targets)
      value = node("row", message.label, ["PRESS"], "0.0.#{place}", targets).merge("row_id" => message.id)
      targets[value["ref_id"]].merge!("place" => place, "row_id" => message.id)
      message.id == @selected ? value.merge("states" => ["selected"], "operations" => []) : value
    end

    def node(role, name, operations, path, targets)
      ref = "@s#{@snapshots}:#{path}"
      targets[ref] = { "name" => name }
      { "ref_id" => ref, "role" => role, "name" => name, "operations" => operations, "states" => [],
        "target_key" => "native:#{path}:#{role}" }
    end
  end

  class Registry
    def begin_dispatch(*, **) = :dispatch
    def finish_dispatch(*) = nil
  end

  # Chooses the first action offered whose label matches, then says it is done.
  class Provider
    attr_reader :capabilities

    def initialize(wanted)
      @wanted = wanted
      @capabilities = Wrangle::DecisionProvider::Capabilities.new(
        protocol: Wrangle::DecisionProvider::PROTOCOL, max_choices: 64, confidence: true, hierarchical: true,
        mutation_qualified: true, provider: "fixture", model: "recorded-v1", runtime: "ruby", transport: "memory"
      )
    end

    def choose(criteria:, **)
      choice = criteria.find { |_, what| what.is_a?(Hash) && what["label"] == @wanted }&.first || "DONE"
      choice = criteria.keys.first unless criteria.key?(choice)
      Wrangle::DecisionProvider::Decision.new(
        choice:, confidence: 0.9, probabilities: { choice => 0.9 }, latency_ms: 1.0
      )
    end

    def mutation_qualified? = true
  end

  def setup
    @helper = ListHelper.new
    @server = server
  end

  def test_selects_a_listed_row_of_300
    seen = @server.send(:observe)
    assert_equal 294, seen.dig("coverage", "only_rows_off_screen")
    refute seen["complete"]

    result = act("Sender 3 · Subject 3")

    assert_equal %w[delivered verified], result["receipt"].values_at("dispatch", "effect")
    assert_equal "row-3", @helper.selected
  end

  def test_a_control_outside_the_list_works_too
    @server.send(:observe)
    assert_equal "delivered", act("Get Mail")["status"]
    assert_equal "Get Mail", @helper.selected
  end

  def test_a_task_selects_a_row
    task = server(Provider.new("Sender 2 · Subject 2"))
    result = task.send(:autonomous_task, "goal" => "Select the message from Sender 2", "steps" => 1)
    assert_equal ["row-2", 1], [@helper.selected, result["actions_taken"]]
  end

  def test_an_old_ref_is_refused_after_a_scroll
    @server.send(:observe)
    @helper.top = 150
    assert_refused act("Sender 3 · Subject 3"), "stale_observation"
  end

  # The unseen row reads the same and lands in the same place, so only its identity tells them apart.
  def test_a_twin_that_moved_into_the_rows_place_is_refused
    @server.send(:observe)
    replace_row_three
    assert_refused act("Sender 3 · Subject 3"), "stale_observation"
  end

  def test_a_twin_that_moves_in_at_the_last_moment_is_refused
    @server.send(:observe)
    @helper.before_execute = -> { replace_row_three }
    assert_refused act("Sender 3 · Subject 3"), "stale_ref"
  end

  def test_a_twin_there_afterwards_does_not_prove_the_effect
    @server.send(:observe)
    execute = @helper.method(:execute)
    @helper.define_singleton_method(:execute) do |**action|
      execute.call(**action).tap { messages[3] = Message.new("twin", messages[3].label) }
    end
    assert_equal %w[delivered unverified], act("Sender 3 · Subject 3")["receipt"].values_at("dispatch", "effect")
  end

  # Timeouts, accessibility errors and the node limit all reach the session as one of these.
  def test_any_other_gap_refuses_every_action
    tree = @helper.snapshot["tree"]
    list = tree["children"].first
    gap = ->(changes) { { "tree" => tree.merge("children" => [list.merge(changes), tree["children"].last]) } }
    nested = { "tree" => tree.merge("children" => [*tree["children"], { "role" => "group", "children_count" => 1 }]) }
    {
      "cut short" => { "cut_short" => true }, "a helper that does not say" => { "cut_short" => nil },
      "more is missing than rows" => gap["children_count" => 295],
      "not said to be rows" => gap["rows_off_screen" => nil],
      "a gap elsewhere" => nested,
      "no gap to explain it" => gap["children_count" => 0]
    }.each do |name, extra|
      @helper.extra = extra
      seen = @server.send(:observe)
      refute seen["coverage"].key?("only_rows_off_screen"), name
      ["Sender 3 · Subject 3", "Get Mail"].each do |label|
        assert_raises(Wrangle::PartialObservation, name) { act(label) }
      end
      task = server(Provider.new("Get Mail"))
      assert_raises(Wrangle::PartialObservation, name) do
        task.send(:autonomous_task, "goal" => "Get mail", "steps" => 1)
      end
    end
    assert_nil @helper.selected
  end

  private

  def server(provider = nil)
    driver = Wrangle::MacOSDriver.new(helper: @helper)
    scope = driver.attach(window_id: "w-1", app: "Mail")
    Wrangle::DesktopSessionServer.new("/nonexistent.sock", {}, driver:, scope:, registry: Registry.new, provider:)
  end

  def act(label)
    ref = @server.send(:current)["candidates"].index { |candidate| candidate["label"] == label } + 1
    @server.send(:step, "ref" => ref)
  end

  def replace_row_three
    @helper.messages[3] = Message.new("twin", @helper.messages[3].label)
  end

  def assert_refused(result, reason)
    assert_equal ["not_delivered", reason], result["receipt"].values_at("dispatch", "reason")
    assert_nil @helper.selected
  end
end
