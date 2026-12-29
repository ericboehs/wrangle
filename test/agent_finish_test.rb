# frozen_string_literal: true

require "test_helper"

class AgentFinishTest < Minitest::Test
  def finish(text, observed: 2, refused: false)
    session = Wrangle::AgentSession.new
    session.instance_variable_set(:@acts, 1)
    session.instance_variable_set(:@corrections, 0)
    run = Wrangle::AgentRun.new(said: text)
    run.no! if refused
    %w[Blue Red].each { run.record_ran("step" => { "action" => "click", "says" => _1 }) }
    run.learn("{\"observed_click\":true}\n" * observed)
    session.send(:final_clicks, run)
  end

  def test_only_complete_observed_orders
    order = "Click Blue then click Red"
    assert_equal "Clicked “Blue”, then “Red”.", finish(order)
    assert_nil finish(order, observed: 1)
    assert_nil finish(order, refused: true)
    assert_nil finish("#{order} and tell me what changed")
    assert_nil finish("#{order} then click Green")
    assert_nil finish("#{order}?")
  end
end
