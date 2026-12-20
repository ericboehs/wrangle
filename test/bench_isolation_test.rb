# frozen_string_literal: true

require_relative "test_helper"
require_relative "../bench/run_skills"
require_relative "../bench/relay_pid"

class BenchIsolationTest < Minitest::Test
  include Bench

  def vm = nil

  def test_fresh_store_is_removed_and_the_previous_store_restored
    original = ENV.fetch("WRANGLE_SKILLS_DIR")
    path = with_run_skills(keep: false) { Wrangle::SkillStore.default.dir }
    refute_equal original, path
    refute File.exist?(path)
    assert_equal original, with_run_skills(keep: true) { Wrangle::SkillStore.default.dir }
  end

  def test_guest_paths_are_created_and_cleaned_in_the_guest
    commands = []
    define_singleton_method(:vm) { true }
    define_singleton_method(:guest) do |command|
      commands << command
      ["/tmp/wrangle-skills-12345678\n", 0]
    end
    path = with_run_skills(keep: false) { ENV.fetch("WRANGLE_SKILLS_DIR") }
    assert_equal "/tmp/wrangle-skills-12345678", path
    assert_equal "rm -rf #{path}", commands.last
  end

  def test_reused_and_group_pids_are_not_shims
    refute RelayPid.shim?(0) { flunk }
    refute RelayPid.shim?(-1) { flunk }
    refute RelayPid.shim?(123) { "ruby another.rb" }
    assert RelayPid.shim?(123) { "ruby /bench/relay_shim.rb 8799" }
  end
end
