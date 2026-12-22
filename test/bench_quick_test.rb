# frozen_string_literal: true

require "stringio"
require_relative "test_helper"
require_relative "../bench/run"

class BenchQuickTest < Minitest::Test
  def report(seconds: {}, passed: true, started: "2026-12-21T10:00:00Z", tools: %w[vnc])
    results = seconds.map { |id, value| { "id" => id, "passed" => passed, "seconds" => value, "tool_calls" => 10 } }
    { "suite" => "quick", "settings" => { "tools" => tools }, "at" => started, "results" => results }
  end

  def verdict(now, before)
    Comparison.new([now], [before]).lines[1].split("  ").last.strip
  end

  def test_a_small_change_in_time_is_the_same
    assert_equal "same", verdict(report(seconds: { "a" => 49 }), report(seconds: { "a" => 40 }))
    assert_equal "same", verdict(report(seconds: { "a" => 15 }), report(seconds: { "a" => 10 })), "5 s is nothing"
    assert_equal "slower +50%", verdict(report(seconds: { "a" => 60 }), report(seconds: { "a" => 40 }))
    assert_equal "faster -50%", verdict(report(seconds: { "a" => 20 }), report(seconds: { "a" => 40 }))
  end

  def test_passing_counts_before_time
    broke = report(seconds: { "a" => 10 }, passed: false)

    assert_equal "worse", verdict(broke, report(seconds: { "a" => 60 }))
    assert_equal "better", verdict(report(seconds: { "a" => 60 }), broke)
  end

  def test_tries_are_pooled_and_totals_cover_shared_tasks_only
    now = [report(seconds: { "a" => 10, "b" => 5 }), report(seconds: { "a" => 90 }),
           report(seconds: { "a" => 20 }, passed: false)]
    lines = Comparison.new(now, [report(seconds: { "a" => 20 })]).lines

    assert_match(%r{^a      2/3   20s  10 +1/1   20s  10 +worse$}, lines[1])
    assert_match(/^b .* -  +new$/, lines[2])
    assert_match(%r{^total  2/3   20s}, lines[3], "b is not in the earlier run, so it is left out")
  end

  def test_the_last_run_is_the_newest_with_the_same_settings
    Dir.mktmpdir do |dir|
      write = ->(name, body) { File.write(File.join(dir, name), JSON.generate(body)) }
      write["quick-1.json", report(started: "2026-12-21T08:00:00Z")]
      write["quick-2.json", report(started: "2026-12-21T09:00:00Z")]
      write["quick-3.json", report(started: "2026-12-21T09:30:00Z", tools: %w[vnc atspi])]
      write["quick-4.json", report(started: "2026-12-21T11:00:00Z")]
      write["quick-5.json", "cut short"]
      File.write(File.join(dir, "quick-6.json"), "{")

      assert_equal "quick-2.json", File.basename(Comparison.last_run(dir, report))
      assert_nil Comparison.last_run(dir, report(started: "2026-12-21T07:00:00Z"))
    end
  end

  # A desk with no guest: what was opened, and a document to hand back.
  class FakeDesk
    attr_reader :opened, :left

    def initialize(saves: true)
      @saves = saves
      @opened = []
    end

    def open(path, accessibility:) = @opened << [File.basename(path), accessibility]
    def saved? = @saves
    def collect(dir) = File.write(File.join(dir, "a.xlsx"), "agent's")
    def atspi_ssh = "ssh vm"
    def leave = @left = true
  end

  # Stands in for the Bench module: pi "runs" and says it is done.
  class FakeBench
    attr_reader :runs

    def initialize = @runs = []
    def vnc_env(_task, _no_text) = { "WRANGLE_VNC" => "guest:1" }
    def fast_model(model) = [model, [], {}]
    def pi_command(_model) = ["pi"]
    def save_transcript(task, _out) = (@saved ||= []) << task["id"]
    def vnc_session_stop(_env) = nil
    def stepper_events(out) = Bench.stepper_events(out)

    def sh(*command, **options)
      return ["abc123\n", 0] if command.first == "git"

      @runs << [command, options]
      events = [{ type: "tool_execution_start", toolName: "vnc", args: { action: "observe" } },
                { type: "message_end", message: { usage: { totalTokens: 50, cost: { total: 0.01 } } } }]
      [events.map { JSON.generate(_1) }.join("\n"), 0]
    end
  end

  # A home with the task's JSON and a grader that answers without OSWorld.
  def with_home(reply, suite: "quick")
    Dir.mktmpdir do |home|
      QuickSuite.tasks(suite).each do |task|
        path = File.join(home, "OSWorld/evaluation_examples/examples/#{task["osworld"]}.json")
        FileUtils.mkdir_p(File.dirname(path))
        file = { url: "https://x/resolve/main/f/a.xlsx", path: "/home/user/a.xlsx" }
        config = [{ type: "download", parameters: { files: [file] } },
                  { type: "open", parameters: { path: file[:path] } }]
        File.write(path, JSON.generate(instruction: "Sort it.", config:))
      end
      FileUtils.mkdir_p([File.join(home, "files/f"), File.join(home, "venv/bin")])
      File.write(File.join(home, "files/f/a.xlsx"), "start")
      python = File.join(home, "venv/bin/python")
      File.write(python, "#!/bin/sh\nwhile read -r line; do echo '#{JSON.generate(reply)}'; done\n")
      File.chmod(0o755, python)
      yield home
    end
  end

  def run_suite(reply, desk: FakeDesk.new, results: QuickSuite::RESULTS, **options)
    name = options.fetch(:suite, "quick")
    with_home(reply, suite: name) do |home|
      bench = FakeBench.new
      out = StringIO.new
      output = options.fetch(:output, File.join(home, "#{name}-now.json"))
      suite = QuickSuite.new(bench, { model: "m/x", only: ["calc-sort"], output: output, against: [] }.merge(options),
                             desk:, home:, out:, results:)
      return [suite.run, bench, desk, out.string]
    end
  end

  def test_the_score_decides_not_the_agent
    report, bench, desk, = run_suite({ "score" => 1.0 })
    row = report["results"].first

    assert row["passed"]
    assert_equal({ "vnc observe" => 1 }, row["actions"])
    assert_equal 50, row["tokens"]
    assert_equal [["a.xlsx", false]], desk.opened
    assert desk.left
    command, options = bench.runs.first
    assert_equal "vnc", command[command.index("--tools") + 1]
    assert_nil options[:env]["WRANGLE_ATSPI_SSH"], "a run without atspi must not inherit it"
    assert_equal 120, options[:timeout]

    refute run_suite({ "score" => 0.0 }).first["results"].first["passed"], "the agent said it was done"
  end

  def test_atspi_runs_get_the_tool_the_guest_and_the_switch
    report, bench, desk, = run_suite({ "score" => 1.0 }, tools: "vnc,atspi")
    command, options = bench.runs.first

    assert_equal "vnc,atspi", command[command.index("--tools") + 1]
    assert(command.one? { _1.end_with?("extensions/atspi.ts") })
    assert_equal "ssh vm", options[:env]["WRANGLE_ATSPI_SSH"]
    assert_equal [["a.xlsx", true]], desk.opened
    assert_equal %w[vnc atspi], report.dig("settings", "tools")
  end

  def test_a_document_that_cannot_be_saved_fails_and_a_broken_grader_stops_the_run
    report, = run_suite({ "score" => 1.0 }, desk: FakeDesk.new(saves: false))

    assert_equal "the document could not be saved", report["results"].first["check"]
    error = assert_raises(RuntimeError) { run_suite({ "error" => "KeyError: x" }) }
    assert_match(/grader failed on calc-sort: KeyError/, error.message)
  end

  def test_repeat_tries_every_task_in_turn
    report, = run_suite({ "score" => 1.0 }, only: %w[calc-sort impress-font], repeat: 2)

    tries = report["results"].map { _1.values_at("id", "try") }
    assert_equal [["calc-sort", 1], ["impress-font", 1], ["calc-sort", 2], ["impress-font", 2]], tries
  end

  # How the film reads a run needs no Pillow, screen or guest, so it runs here.
  def test_the_films_own_checks
    out, status = Open3.capture2e("python3", File.expand_path("bench_film_check.py", __dir__))

    assert_predicate status, :success?, out
  end

  def test_a_task_list_can_set_its_own_time_limit
    assert_equal 120, QuickSuite.limit("quick")
    assert_equal 300, QuickSuite.limit("candidates")
  end

  def test_unknown_tools_tasks_and_suites_are_refused
    assert_raises(ArgumentError) { QuickSuite.new(FakeBench.new, { tools: "vnc,safari" }, desk: FakeDesk.new) }
    assert_raises(ArgumentError) { QuickSuite.new(FakeBench.new, { suite: "nope" }, desk: FakeDesk.new) }
    assert_raises(ArgumentError) { QuickSuite.new(FakeBench.new, { suite: "../quick" }, desk: FakeDesk.new) }
    assert_raises(ArgumentError) { run_suite({ "score" => 1.0 }, only: ["nope"]) }
  end

  def test_any_manifest_suite_runs_with_its_own_name_and_output_prefix
    Dir.mktmpdir do |results|
      report, = run_suite({ "score" => 1.0 }, suite: "candidates", only: ["calc-total-revenue"],
                                              output: nil, results:)

      assert_equal "candidates", report["suite"]
      ids = report["results"].map { _1["id"] }
      assert_equal ["calc-total-revenue"], ids
      assert_match(/\Acandidates-\d{8}-\d{6}\.json\z/, Dir.children(results).first)
    end
  end

  def test_candidates_manifest_matches_quick_and_has_unique_tasks_and_files
    manifest = JSON.parse(File.read(QuickSuite.manifest("candidates")))
    quick = JSON.parse(File.read(QuickSuite.manifest))

    assert_equal quick["osworld_revision"], manifest["osworld_revision"]
    tasks = manifest["tasks"]
    ids = tasks.map { _1["id"] }
    osworld = tasks.map { _1["osworld"] }
    assert_equal ids.uniq, ids
    assert_equal osworld.uniq, osworld
    quick_ids = quick["tasks"].map { _1["osworld"] }
    assert_empty osworld & quick_ids
    tasks.each do |task|
      assert_match(%r{\Alibreoffice_(calc|writer|impress)/}, task["osworld"])
      assert_includes %w[Calc Writer Impress], task["app"]
      refute_empty task["title"].to_s
      refute_empty task["files"]
      task["files"].each do |url, sha|
        assert_match(%r{\Ahttps://huggingface\.co/}, url)
        assert_match(/\A[0-9a-f]{64}\z/, sha)
      end
    end
  end

  def test_setup_takes_an_optional_suite_name
    setup = File.expand_path("../bench/osworld/setup", __dir__)
    out, status = Open3.capture2e("sh", setup, "does-not-exist")

    refute_predicate status, :success?
    assert_match(/no such suite: does-not-exist/, out)
  end

  def test_transcripts_keep_each_message_once
    bench = Class.new { include Bench }.new
    types = %w[session message_start message_update message_end tool_execution_start tool_execution_end turn_end
               agent_end]
    kept = bench.send(:whole_events, types.map { "{\"type\":\"#{_1}\",\"x\":1}\n" }.join)

    kept_types = kept.lines.map { JSON.parse(_1)["type"] }
    assert_equal %w[session message_end tool_execution_start], kept_types
  end
end
