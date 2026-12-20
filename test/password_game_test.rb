# frozen_string_literal: true

require_relative "test_helper"
require_relative "../bench/password_game"

class PasswordGameTest < Minitest::Test
  class Runner
    include PasswordGame

    attr_reader :commands

    def initialize(bold: true)
      @commands = []
      @bold = bold
    end

    def show_box = nil

    def plain_vowels = []

    def actions(*command)
      @commands << command
      ref = @commands.size
      list = [{ "kind" => "fill", "role" => "textbox", "ref" => ref }]
      list << { "kind" => "click", "label" => "Bold (⌘B)", "ref" => ref + 10 } if @bold
      list
    end
  end

  def test_formats_maximal_runs_with_fresh_refs_and_unicode_offsets
    runner = Runner.new
    runner.send(:bold_vowels, "🥚aEbU")
    assert_equal [["observe"], ["act", "1", "--select-range", "1:3"], ["act", "12"],
                  ["observe"], ["act", "4", "--select-range", "4:5"], ["act", "15"]], runner.commands
  end

  def test_skips_missing_toolbar
    runner = Runner.new(bold: false)
    runner.send(:bold_vowels, "aeiou")
    assert_equal [["observe"]], runner.commands
  end

  def test_runs_groups_consecutive_offsets
    assert_equal [[3, 5], [7, 8], [9, 11]], PasswordGame.runs([3, 4, 7, 9, 10])
  end
end
