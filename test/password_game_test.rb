# frozen_string_literal: true

require_relative "test_helper"
require_relative "../bench/password_game"

class PasswordGameTest < Minitest::Test
  class Runner
    include PasswordGame

    attr_reader :commands, :asked

    # `plain` is what the page reports as not yet bold, one read per call.
    def initialize(bold: true, plain: [])
      @commands = []
      @bold = bold
      @plain = plain
      @asked = []
    end

    def show_box = nil

    def plain_letters(letters)
      @asked << letters
      @plain.shift || []
    end

    def actions(*command)
      @commands << command
      ref = @commands.size
      list = [{ "kind" => "fill", "role" => "textbox", "ref" => ref }]
      list << { "kind" => "click", "label" => "Bold (⌘B)", "ref" => ref + 10 } if @bold
      list
    end
  end

  def test_bolds_only_runs_the_page_shows_as_plain_with_fresh_refs
    runner = Runner.new(plain: [[1, 2, 4], []])
    runner.send(:bold_letters, "AEIOUY")
    assert_equal [["observe"], ["act", "1", "--select-range", "1:3"], ["act", "12"],
                  ["observe"], ["act", "4", "--select-range", "4:5"], ["act", "15"]], runner.commands
    assert_equal %w[aeiouy aeiouy], runner.asked
  end

  def test_nothing_plain_means_no_clicks_and_y_counts_by_default
    runner = Runner.new(plain: [[]])
    runner.send(:bold_letters, "")
    assert_empty runner.commands
    assert_equal ["aeiouy"], runner.asked
  end

  def test_skips_missing_toolbar
    runner = Runner.new(bold: false, plain: [[0, 1]])
    runner.send(:bold_letters, "aeiou")
    assert_equal [["observe"]], runner.commands
  end

  def test_runs_groups_consecutive_offsets
    assert_equal [[3, 5], [7, 8], [9, 11]], PasswordGame.runs([3, 4, 7, 9, 10])
  end

  def test_a_still_failing_guess_is_remembered_once_and_counts_as_new
    rejected = Hash.new { |hash, key| hash[key] = [] }
    assert PasswordGame.new_rejection?(rejected, { "14" => "Serbia", "16" => "Qxf2+" }, [14])
    refute PasswordGame.new_rejection?(rejected, { "14" => "serbia" }, [14])
    refute PasswordGame.new_rejection?(rejected, { "14" => "Croatia" }, [15])
    assert_equal({ 14 => ["Serbia"] }, rejected)
  end
end
