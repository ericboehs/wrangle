# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "time"
require "tmpdir"
require_relative "comparison"
require_relative "film"
require_relative "office_desk"

# `--suite NAME`: an OSWorld office task list in LibreOffice on the Omarchy guest. `quick` is six tasks,
# about five minutes in all; any other bench/osworld/NAME.json works the same way.
#
# Each starts from the same file in the same window and is scored by OSWorld's checker, which compares the
# saved document with a reference; what the agent says counts for nothing. The start and the score never
# vary, so whatever differs between two runs is the agent. `bench/osworld/setup NAME` fetches what it needs.
class QuickSuite
  SUITE_NAME = /\A[a-z0-9][a-z0-9-]*\z/
  GRADER = File.expand_path("osworld/grade.py", __dir__)
  RESULTS = File.expand_path("results", __dir__)
  LIMIT = 120
  TOOLS = [%w[vnc], %w[vnc atspi]].freeze

  def self.home = ENV.fetch("WRANGLE_OSWORLD_HOME", File.expand_path("~/.wrangle/osworld"))
  def self.manifest(suite = "quick") = File.expand_path("osworld/#{suite}.json", __dir__)
  def self.limit(suite) = JSON.parse(File.read(manifest(suite))).fetch("limit", LIMIT)
  def self.tasks(suite = "quick") = JSON.parse(File.read(manifest(suite))).fetch("tasks")

  # bench: the Bench module (or a stand-in), for running pi and reading its events.
  def initialize(bench, options, desk: OfficeDesk.new, home: self.class.home, out: $stdout, results: RESULTS)
    @bench = bench
    @options = options
    @suite = options.fetch(:suite, "quick")
    raise ArgumentError, "no such suite: #{@suite}" unless
      @suite.match?(SUITE_NAME) && File.exist?(self.class.manifest(@suite))

    @tools = options.fetch(:tools, "vnc").split(",")
    @desk = desk
    @home = home
    @out = out
    @results = results
    raise ArgumentError, "--tools takes vnc or vnc,atspi" unless TOOLS.include?(@tools)
  end

  def run
    tasks = self.class.tasks(@suite).select { @options[:only].nil? || @options[:only].include?(_1["id"]) }
    raise ArgumentError, "no such #{@suite} task: #{@options[:only].join(", ")}" if tasks.empty?

    check_setup!
    started = Time.now
    start_film(started) if @options[:record]
    results = with_grader { (1..@options.fetch(:repeat, 1)).flat_map { |try| tasks.map { |task| attempt(task, try) } } }
    finish(results, started)
  ensure
    @film&.stop
    @bench.vnc_session_stop(env) if @ready
    @desk.leave if @ready
  end

  def finish(results, started)
    report = { "suite" => @suite, "settings" => settings, "at" => started.utc.iso8601,
               "wrangle_revision" => @bench.sh("git", "-C", Bench::ROOT, "rev-parse", "--short", "HEAD").first.strip,
               "minutes" => ((Time.now - started) / 60).round(1), "passed" => results.count { _1["passed"] },
               "total" => results.length, "results" => results }
    path = @options[:output] || File.join(@results, "#{@suite}-#{started.strftime("%Y%m%d-%H%M%S")}.json")
    File.write(path, "#{JSON.pretty_generate(report)}\n")
    @out.puts("#{report["passed"]}/#{report["total"]} passed in #{report["minutes"]} min → #{path}")
    compare(report, path)
    film(report) if @film
    report
  end

  def film(report)
    @film.stop
    video = File.join(@results, "videos", "#{@film_name}.mp4")
    @out.puts("", "drawing the film…")
    report["video"] = @film.render(video)
  end

  # Everything that changes a run's speed or success other than wrangle itself.
  def settings
    { "model" => @options[:model], "guest" => OmarchyGuest::NAME, "tools" => @tools, "limit" => limit,
      "detector" => env.key?("WRANGLE_VNC_DETECTOR"), "grounder" => env.key?("WRANGLE_VNC_GROUNDER") }
      .merge(@options[:record] ? { "recorded" => true } : {})
  end

  private

  def python = File.join(@home, "venv/bin/python")

  def start_film(started)
    @film_name = "#{@suite}-#{started.strftime("%Y%m%d-%H%M%S")}"
    @film = Film.new(File.join(@results, "videos", @film_name),
                     python:, capture: @desk.capture_command(Film::CAPTURE))
    @film.note("run", model: @options.fetch(:model_name, @options[:model].split("/").last), tools: @tools.join(" + "))
  end

  def compare(report, path)
    before = @options[:against] || [Comparison.last_run(@results, report, except: path)].compact
    return @out.puts("no earlier run with the same settings to compare with") if before.empty?

    @out.puts("", "against #{before.map { File.basename(_1) }.join(", ")}",
              Comparison.new([report], Comparison.load(before)).lines)
  end

  def check_setup!
    needed = %w[venv/bin/python OSWorld/evaluation_examples files]
    raise "run bench/osworld/setup first (#{@home} is missing or incomplete)" unless
      needed.all? { File.exist?(File.join(@home, _1)) }

    @ready = true
  end

  # A list of harder tasks sets its own limit, in seconds.
  def limit = [@options[:task_timeout], self.class.limit(@suite)].compact.min

  def env
    @env ||= begin
      extra = @tools.include?("atspi") ? { "WRANGLE_ATSPI_SSH" => @desk.atspi_ssh } : { "WRANGLE_ATSPI_SSH" => nil }
      @bench.vnc_env({}, false).merge(extra)
    end
  end

  def attempt(task, try)
    source = JSON.parse(File.read(File.join(@home, "OSWorld/evaluation_examples/examples/#{task["osworld"]}.json")))
    setup = seconds { @desk.open(start_file(source), accessibility: @tools.include?("atspi")) }
    out = code = nil
    @film&.note("task", id: task["id"], title: task["title"], app: task["app"], try:,
                        instruction: source["instruction"])
    spent = seconds { out, code = play(task, source["instruction"]) }
    @film&.note("played")
    @bench.save_transcript({ "id" => "#{@suite}-#{task["id"]}" }, out)
    row = { "id" => task["id"], "title" => task["title"], "app" => task["app"], "try" => try,
            "seconds" => spent, "setup_seconds" => setup, "ended" => code&.zero? ? "done" : "stopped" }
    row = row.merge(grade(task), measures(out))
    @film&.note("result", passed: row["passed"], seconds: spent, check: row["check"])
    @out.puts(format("%<mark>-4s %<id>-17s %<seconds>6.1fs %<calls>3d calls  %<check>s",
                     mark: row["passed"] ? "PASS" : "FAIL", id: task["id"], seconds: spent,
                     calls: row["tool_calls"], check: row["check"]))
    row
  end

  def seconds
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
    (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round(1)
  end

  def start_file(source)
    opened = File.basename(source["config"].find { _1["type"] == "open" }.dig("parameters", "path"))
    urls = source["config"].select { _1["type"] == "download" }.flat_map { _1.dig("parameters", "files") }
    url = urls.find { File.basename(_1["path"]) == opened }.fetch("url")
    path = File.join(@home, "files", url.split("/resolve/main/").last)
    return path if File.basename(path) == opened

    copy = File.join(Dir.mktmpdir("wrangle-#{@suite}"), opened)
    FileUtils.cp(path, copy)
    copy
  end

  def play(task, instruction)
    extensions = @tools.flat_map { ["-e", File.join(Bench::ROOT, "extensions", "#{_1}.ts")] }
    model, fast, fast_env = @bench.fast_model(@options[:model])
    @bench.sh(*@bench.pi_command(model), "-p", "--mode", "json", "--no-session", "--no-extensions", "--no-mcp",
              "--no-context-files", "--no-skills", # one person's AGENTS.md must not change the score
              *extensions, *fast, "--tools", @tools.join(","), "--model", model, prompt(task, instruction),
              timeout: limit, env: env.merge(fast_env), on_line: @film&.method(:line))
  end

  def prompt(task, instruction)
    <<~PROMPT
      You control a remote Linux desktop (Omarchy, Hyprland) only through these tools: #{@tools.join(" and ")}.
      LibreOffice #{task["app"]} is open with the task's document. Shortcuts use ctrl.
      Do this in the open document, using its own interface, and nothing else: #{instruction}
      Check the result, close any dialog you opened, and leave the document open. You need not save it. Then reply DONE.
    PROMPT
  end

  def grade(task)
    Dir.mktmpdir("wrangle-#{@suite}") do |dir|
      return { "passed" => false, "check" => "the document could not be saved" } unless @desk.saved?

      @desk.collect(dir)
      @grader.puts(JSON.generate("task" => task["osworld"], "results" => dir))
      reply = JSON.parse(@grader.gets || raise("the OSWorld grader stopped; see #{grader_log}"))
      raise "the OSWorld grader failed on #{task["id"]}: #{reply["error"]}" if reply["error"]

      { "passed" => reply["score"] >= 1.0, "score" => reply["score"], "check" => "score #{reply["score"]}" }
    end
  end

  def grader_log = File.join(@home, "grader.log")

  # Its checkers take seconds to import, so one process grades the whole run.
  def with_grader
    IO.popen([python, GRADER, "serve", @home, { err: grader_log }], "r+") do |io|
      @grader = io
      yield
    end
  end

  def measures(out)
    events = @bench.stepper_events(out)
    calls = events.select { _1["type"] == "tool_execution_start" }
    usage = events.select { _1["type"] == "message_end" }.filter_map { _1.dig("message", "usage") }
    { "tool_calls" => calls.length,
      "actions" => calls.map { |call| "#{call["toolName"]} #{call.dig("args", "action")}" }.tally,
      "tool_errors" => events.count { _1["type"] == "tool_execution_end" && _1["isError"] },
      "tokens" => usage.sum { _1["totalTokens"].to_i }, "cost" => usage.sum { _1.dig("cost", "total").to_f }.round(4) }
  end
end
