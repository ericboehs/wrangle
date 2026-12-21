# frozen_string_literal: true

require_relative "test_helper"
require_relative "../bench/run"

class BenchLearningTest < Minitest::Test
  include Bench

  def setup
    @task = { "id" => "game", "surface" => "safari", "check" => { "type" => "password_game" } }
    @scores = {}
    @events = []
    @rules = [18, 23, 21]
  end

  def vm = "fake"
  def sh(*) = flunk("unexpected command")
  def guest(command, **) = [@events.push(command).last, 0]
  def osa(script, **) = [@events.push(script).last, 0]
  def clear_safari = @events << :clear
  def prepare(*) = @events << :prepare
  def clear_site_log(*) = nil
  def sync_site_log(*) = nil
  def cleanup_attempt(*) = nil
  def notes_directory = @directory
  def start_recording(task) = @events.push(:start) && "video#{task["attempt"]}"
  def stop_recording(video) = @events.push(:stop) && video
  def run_task(*) = @events.push(:run) && {}
  def password_game_text(*) = @events.push(:score) && "Rule #{@rules.shift}"
  def read_learning_notes(_, prior) = @events.push(:read) && "#{prior}x"

  def test_learning
    define_singleton_method(:open_learning_notes) { |_, notes| @events << notes }
    Dir.mktmpdir do |dir|
      @directory = dir
      result = nil
      output, = capture_io { result = run_row(@task, nil, { learn: 3, record: true }, nil) }
      cycle = %i[start run score stop read]
      assert_equal [:clear, "", *cycle, :prepare, :clear, "## Attempt 1\nx", *cycle,
                    :prepare, :clear, "## Attempt 1\nxx", *cycle], @events
      assert_equal 23, result["score"]
      assert_equal "video2", result["video"]
      assert_equal(["## Attempt 1\nx", "## Attempt 1\nxx", "## Attempt 1\nxxx"],
                   result["attempts"].map { File.read(_1.fetch("notes")) })
      assert_includes output, "best Rule 23 on attempt 2; 18 → 23 → 21"
    end
  end

  def test_normal
    capture_io do
      result = run_row(@task, nil, { record: true }, nil)
      refute result.key?("attempts")
      assert_equal %i[clear start run stop score], @events
    end
    refute_includes stepper_prompt(@task, ""), "TextEdit"
  end

  def test_prompts
    task = @task.merge("total" => 3)
    first, second = [1, 2].map { stepper_prompt(task.merge("attempt" => _1), "") }
    assert_includes first, "attempt 1 of 3"
    assert_includes first, "empty so far"
    assert_includes second, "attempt 2 of 3"
    assert_includes second, "Notes from your earlier attempts"
    assert_includes second, "counts as shown to you"
    refute_includes second, "empty so far"
  end

  def test_notes_are_only_stdin
    notes = "'\"\n$(echo surprise)"
    calls = []
    shell = Object.new
    shell.define_singleton_method(:capture2e) do |*args, stdin_data:|
      calls << [args, stdin_data]
      ["", Struct.new(:success?).new(true)]
    end
    assert open_learning_notes("file", notes, shell:)
    assert_equal [[%w[tart exec -i fake sh -c] + ["cat > file"], notes]], calls
    refute_includes @events.join, "surprise"
  end

  def test_notes_history_grows_by_attempt
    first = Bench.merge_learning_notes("", "feed Paul", 1)

    assert_equal "## Attempt 1\nfeed Paul", first
    second = Bench.merge_learning_notes(first, "do not overfeed", 2)

    assert_equal "## Attempt 1\nfeed Paul\n\n## Attempt 2\ndo not overfeed", second
    assert_equal second, Bench.merge_learning_notes(second, second, 3), "untouched notes add nothing"
    assert_equal "#{second}\nmore", Bench.merge_learning_notes(second, "#{second}\nmore", 3)
  end
end
