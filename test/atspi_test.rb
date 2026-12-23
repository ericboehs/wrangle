# frozen_string_literal: true

require "stringio"
require_relative "test_helper"

# `wrangle atspi` against a stand-in for ssh: a script that records what it was sent and prints the next
# canned guest reply. What the toolkits really do is covered by script/atspi_acceptance.
class AtspiTest < Minitest::Test
  def setup
    super
    @dir = Dir.mktmpdir("wrangle-atspi-test")
    @ssh = File.join(@dir, "fake-ssh")
    File.write(@ssh, <<~SH)
      #!/bin/sh
      printf '%s\\n' "$@" > #{@dir}/argv
      echo x >> #{@dir}/calls
      cat > #{@dir}/stdin
      echo "a login banner"
      cat #{@dir}/reply
      exit $(cat #{@dir}/status 2>/dev/null || echo 0)
    SH
    File.chmod(0o755, @ssh)
  end

  def teardown
    FileUtils.remove_entry(@dir)
    super
  end

  def atspi(**) = Wrangle::Atspi.new(ssh: "#{@ssh} host", home: File.join(@dir, "home"), **)

  def answer(reply) = File.write(File.join(@dir, "reply"), "WRANGLE-ATSPI #{JSON.generate(reply)}\n")

  def sent
    literal = File.read(File.join(@dir, "stdin")).lines.last[/\Amain\((.*)\)\n\z/, 1]
    JSON.parse(JSON.parse(literal))
  end

  def node(path, name, ops: ["press"], role: "button", **extra)
    { "path" => path, "role" => role, "name" => name, "name_sha" => "sha-#{name}", "look" => "look-#{name}",
      "states" => [], "depth" => 1, "ops" => ops }.merge(extra.transform_keys(&:to_s))
  end

  def seen(*nodes, pid: 7, **extra)
    { "app" => { "name" => "calc", "pid" => pid, "bus" => ":1.#{pid}", "toolkit" => "GTK 4" }, "windows" => [],
      "nodes" => nodes, "limits" => [], "hint" => nil }.merge(extra.transform_keys(&:to_s))
  end

  def run_command(*argv, input: "")
    out = StringIO.new
    err = StringIO.new
    old = ENV.fetch("WRANGLE_HOME", nil)
    ENV["WRANGLE_HOME"] = @dir
    code = Wrangle::AtspiCommand.run([*argv, "--ssh", "#{@ssh} host"], out: out, err: err, input: StringIO.new(input))
    [code, out.string, err.string]
  ensure
    ENV["WRANGLE_HOME"] = old
  end

  def test_only_python_reaches_the_shell_and_text_travels_on_stdin
    answer(seen(node("/a", "Name", ops: ["set-text"])))
    guest = atspi
    guest.observe("calc")
    guest.set_text(1, "it's \"quoted\" $HOME `id` 🥚\nline two")

    assert_equal %w[host python3 -], File.read(File.join(@dir, "argv")).split("\n")
    assert_equal "it's \"quoted\" $HOME `id` 🥚\nline two", sent["text"]
    assert_equal({ "path" => "/a", "role" => "button", "name_sha" => "sha-Name" }, sent["target"])
    assert_equal [7, ":1.7"], sent.values_at("pid", "bus")
  end

  def test_an_element_keeps_its_number_while_it_lives
    answer(seen(node("/a", "One"), node("/b", "Two")))
    guest = atspi
    guest.observe("calc")
    answer(seen(node("/c", "Three"), node("/b", "Two")))
    refs = guest.observe("calc")["nodes"].to_h { [_1["name"], _1["ref"]] }

    assert_equal({ "Three" => 3, "Two" => 2 }, refs, "a number is never handed to another element")
    error = assert_raises(Wrangle::Atspi::Refusal) { guest.press(9) }
    assert_equal "stale", error.kind
  end

  # A press's reply leaves out closed menus, but the item numbered by an earlier look still works. Whether
  # an element is still there is for the guest to say, by its path.
  def test_an_element_missing_from_a_reply_keeps_its_number
    answer(seen(node("/a", "One"), node("/item", "Sort", role: "menu item", place: [0, 3])))
    guest = atspi
    guest.observe("calc", all: true)
    answer(seen(node("/a", "One")))
    guest.press(1)
    guest.press(2)

    assert_equal({ "path" => "/item", "role" => "menu item", "name_sha" => "sha-Sort", "place" => [0, 3] },
                 sent["target"])
  end

  def test_another_app_starts_its_own_numbers
    guest = atspi
    answer(seen(node("/a", "One"), node("/b", "Two")))
    guest.observe("calc")
    answer(seen(node("/z", "Other"), pid: 8))

    assert_equal 1, guest.observe("writer")["nodes"].first["ref"]
  end

  def test_secrets_are_masked_and_nothing_on_screen_is_stored
    key = "sk-ant-#{"a1B2" * 10}"
    answer(seen(node("/a", "Copy #{key}"), node("/b", "Body", ops: [], text: "key #{key}")))
    reply = atspi.observe("calc")

    refute_includes reply.to_json, key
    assert_match(/⟦secret 1/, reply["nodes"].last["text"])
    stored = Dir[File.join(@dir, "home", "*.json")].first
    refute_match(/Copy|Body/, File.read(stored).gsub(/(sha|look)-[^"]*/, ""))
    assert_equal 0o600, File.stat(stored).mode & 0o777
  end

  def test_a_press_sends_the_last_look_without_editable_fields
    answer(seen(node("/a", "Go", editable: false), node("/f", "Field", ops: ["set-text"], editable: true)))
    guest = atspi
    guest.observe("calc")
    guest.press(1)

    assert_equal({ "/a" => "look-Go" }, sent["looks"], "typed text is not something that changes by itself")
  end

  def test_a_guest_without_a_reply_names_the_reason
    File.write(File.join(@dir, "reply"), "python3: command not found\n")
    File.write(File.join(@dir, "status"), "127")
    error = assert_raises(Wrangle::DriverUnavailable) { atspi.apps }

    assert_match(/exit 127.*command not found/, error.message)
  end

  def test_a_timeout_during_an_action_says_it_may_have_happened
    answer(seen(node("/a", "Go")))
    guest = atspi(timeout: 2)
    guest.observe("calc")
    File.write(@ssh, "#!/bin/sh\nexec sleep 30\n")
    error = assert_raises(Wrangle::DriverTimeout) { atspi(timeout: 0.3).press(1) }

    assert_match(/may have happened/, error.message)
  end

  def test_it_needs_an_ssh_command_and_a_plain_label
    error = assert_raises(Wrangle::DriverUnavailable) { Wrangle::Atspi.new(ssh: nil, home: @dir, local: false).apps }
    assert_match(/WRANGLE_ATSPI_SSH/, error.message)
    assert_raises(ArgumentError) { atspi(label: "../other") }
  end

  def test_without_ssh_a_linux_desktop_reads_itself
    local = Wrangle::Atspi.new(ssh: nil, home: @dir, local: true)
    command = local.instance_variable_get(:@command)

    assert_equal "-", command.last
    assert_match(/python3\z/, command.first)
    assert_equal %w[ssh vm python3 -],
                 Wrangle::Atspi.new(ssh: "ssh vm", home: @dir, local: true).instance_variable_get(:@command)
  end

  def test_observe_prints_controls_and_words_once
    answer(seen(node("/w", "Window", ops: [], role: "panel"), node("/a", "Save file"),
                node("/b", "Save file", ops: [], role: "label", depth: 2),
                node("/c", "Ready", ops: [], role: "label"),
                node("/d", "Option", ops: [], role: "check box"),
                node("/e", "Undo", ops: [], states: ["disabled"]),
                node("/p", "", ops: [], role: "password text", protected: true),
                limits: ["table 'S': read 400 visible cells; scroll for the rest"]))
    code, out, = run_command("observe", "calc")

    assert_equal 0, code
    assert_equal ['   1  button  "Save file"  (press)', '      label  "Ready"',
                  '      check box  "Option"  (no AT-SPI action; use VNC)', '      button  "Undo"  [disabled]',
                  "      password text  (protected: not read)",
                  "limit: table 'S': read 400 visible cells; scroll for the rest"], out.lines(chomp: true).drop(2)
  end

  # GTK 4's menu button: a toggle button that can be pressed, in a button of the same name that cannot.
  def test_a_menu_button_is_listed_once
    answer(seen(node("/m", "View", ops: []), node("/t", "View", role: "toggle button", parent: "/m", depth: 2),
                node("/o", "Other", ops: []), node("/u", "Else", role: "toggle button", parent: "/o", depth: 2)))
    _, out, = run_command("observe", "files")

    assert_equal ['   1  toggle button  "View"  (press)', '      button  "Other"  (no AT-SPI action; use VNC)',
                  '   2  toggle button  "Else"  (press)'], out.lines(chomp: true).drop(2)
  end

  def test_menu_items_show_their_menus_once
    menus = [node("/d", "Data", role: "menu"), node("/s", "Sort", role: "menu", parent: "/d", depth: 2),
             node("/i", "Descending", role: "menu item", parent: "/s", depth: 3),
             node("/c", "Data", role: "menu", ops: []), node("/t", "Sort", role: "menu", parent: "/c", depth: 2),
             node("/j", "Descending", role: "menu item", parent: "/t", depth: 3)]
    answer(seen(*menus))
    _, out, = run_command("observe", "calc", "--all", "--match", "descending")

    assert_equal ['   3  menu item  "Data > Sort > Descending"  (press)'], out.lines(chomp: true).drop(2)
  end

  def test_closed_menus_come_after_what_is_on_screen
    answer(seen(node("/m", "Sort", role: "menu item", showing: false), node("/b", "Sort", showing: true)))
    _, out, = run_command("observe", "calc", "--all", "--match", "sort")

    assert_equal ['   2  button  "Sort"  (press)', '   1  menu item  "Sort"  (press)'], out.lines(chomp: true).drop(2)
  end

  def test_spreadsheet_cells_are_one_line_per_row
    cell = lambda do |name, text, top, screen = nil|
      node("/#{name}", name, ops: [], role: "table cell", text: text, box: [0, top, 9, 9], screen: screen).compact
    end
    answer(seen(cell["A1", "Week", 10, [5, 6]], cell["B1", "Sales", 10], cell["C1", nil, 10], cell["A2", nil, 20]))
    _, rows, = run_command("observe", "calc")
    _, one, = run_command("observe", "calc", "--match", '"C1"')

    assert_equal ['      row  A1 "Week" at 5,6 | B1 "Sales"',
                  "      (2 empty cells not listed; --match '\"D2\"' finds one)"], rows.lines(chomp: true).drop(2)
    assert_equal ['      table cell  "C1"'], one.lines(chomp: true).drop(2)
  end

  def test_match_and_the_line_cap_say_what_they_hide
    answer(seen(*(1..200).map { node("/#{_1}", "Item #{_1}") }))
    _, capped, = run_command("observe", "calc")
    _, matched, = run_command("observe", "calc", "--match", "item 19\\d")

    assert_match(/refs 200; showing 120 of 200 lines, --match or --all for more/, capped)
    assert_match(/refs 200; showing 10 of 200 lines$/, matched)
  end

  def test_exit_codes_tell_confirmed_from_unconfirmed_and_stale
    answer(seen(node("/a", "Go")))
    run_command("observe", "calc")
    changes = [{ "kind" => "changed", "path" => "/a", "role" => "button", "from" => "'Go'", "to" => "'Gone'" },
               { "kind" => "changed", "path" => "/t", "role" => "label", "from" => "'1'", "to" => "'2'",
                 "restless" => true }]
    answer(seen(node("/a", "Go"), verdict: "confirmed", detail: "the app changed", changes: changes))
    code, out, = run_command("press", "1")
    assert_equal 0, code
    assert_match(/^confirmed: the app changed\n  changed: 1 button 'Go' -> 'Gone'\n.*changes by itself/, out)

    answer(seen(node("/a", "Go"), verdict: "unconfirmed", detail: "nothing changed", changes: []))
    code, out, = run_command("press", "1")
    assert_equal 1, code
    assert_match(/NOT CONFIRMED.*\nIt may still have worked/, out)

    answer({ "error" => "that element is gone; observe again", "kind" => "stale" })
    assert_equal [3, "", "that element is gone; observe again\n"], run_command("press", "1")
  end

  def test_usage_errors_are_two
    answer(seen)
    ["press one", "press", "fly", "observe calc --match (", "press 1 --nope", ""].each do |line|
      assert_equal 2, run_command(*line.split).first, line
    end
  end

  def test_set_text_reads_stdin_for_a_dash
    answer(seen(node("/a", "Name", ops: ["set-text"])))
    run_command("observe", "calc")
    answer(seen(node("/a", "Name", ops: ["set-text"]), verdict: "confirmed", detail: "ok", changes: []))
    code, = run_command("set-text", "1", "-", input: "from stdin")

    assert_equal 0, code
    assert_equal "from stdin", sent["text"]
  end

  def test_apps_points_out_what_exposes_nothing
    window = { "pid" => 9, "class" => "chromium", "title" => "New Tab", "workspace" => "1" }
    answer({ "enabled" => false, "silent" => [window],
             "apps" => [{ "name" => "calc", "pid" => 7, "toolkit" => "GTK 4", "children" => 1, "windows" => [] }] })
    _, out, = run_command("apps")

    assert_match(/accessibility off/, out)
    assert_match(/9  exposes nothing  chromium "New Tab" on workspace 1/, out)
  end

  def test_steps_validates_the_whole_batch_before_sending
    answer(seen(node("/a", "Go"), node("/f", "Field", ops: ["set-text"])))
    run_command("observe", "calc")
    too_long = "x" * (Wrangle::Atspi::MAX_SET_TEXT + 1)
    bad = [
      ["steps", "--batch", "not json"],
      ["steps", "--batch", "[]"],
      ["steps", "--batch", JSON.generate(Array.new(17) { { action: "press", ref: 1 } })],
      ["steps", "--batch", '[{"action":"click","ref":1}]'],
      ["steps", "--batch", '[{"action":"press","ref":1,"extra":true}]'],
      ["steps", "--batch", '[{"action":"press","ref":1,"name":"Go"}]'],
      ["steps", "--batch", '[{"action":"press"}]'],
      ["steps", "--batch", '[{"action":"set_text","ref":2}]'],
      ["steps", "--batch", JSON.generate([{ action: "set_text", ref: 2, text: too_long }])],
      ["steps"]
    ]
    bad.each do |argv|
      FileUtils.rm_f(File.join(@dir, "argv"))
      code, _, err = run_command(*argv)
      assert_equal 2, code, argv.join(" ")
      assert_match(/step|steps/, err)
      refute File.exist?(File.join(@dir, "argv")), "nothing is sent for #{argv.join(" ")}"
    end
    FileUtils.rm_f(File.join(@dir, "argv"))
    code, _, err = run_command("steps", "--batch", '[{"action":"press","ref":99}]')
    assert_equal 3, code
    assert_match(/step 1: no ref 99/, err)
    refute File.exist?(File.join(@dir, "argv"))
  end

  def test_steps_runs_in_one_ssh_call_and_prints_each_step
    answer(seen(node("/a", "Go"), node("/f", "Field", ops: ["set-text"])))
    run_command("observe", "calc")
    steps = [
      { "index" => 0, "action" => "press", "label" => "Go", "status" => "confirmed",
        "verdict" => "confirmed", "detail" => "the app changed" },
      { "index" => 1, "action" => "set_text", "label" => "Field", "status" => "confirmed",
        "verdict" => "confirmed", "detail" => "the field reads back exactly" }
    ]
    changes = [{ "kind" => "changed", "path" => "/a", "role" => "button", "from" => "'Go'", "to" => "'Gone'" }]
    outcome = { verdict: "confirmed", detail: "2 of 2 steps confirmed", steps: steps,
                completed: 2, total: 2, changes: changes }
    answer(seen(node("/a", "Go"), node("/f", "Field", ops: ["set-text"]), **outcome))
    batch = [{ action: "press", ref: 1 }, { action: "set_text", name: "Field", text: "hi" }]
    FileUtils.rm_f(File.join(@dir, "calls"))
    code, out, = run_command("steps", "--batch", JSON.generate(batch))

    assert_equal 0, code
    assert_equal 1, File.readlines(File.join(@dir, "calls")).length
    assert_equal "steps", sent["op"]
    assert_equal({ "path" => "/a", "role" => "button", "name_sha" => "sha-Go" }, sent["steps"][0]["target"])
    assert_equal({ "action" => "set_text", "name" => "Field", "text" => "hi" }, sent["steps"][1])
    assert sent.key?("looks")
    assert_equal ['step 1 press "Go" confirmed: the app changed',
                  'step 2 set_text "Field" confirmed: the field reads back exactly',
                  "batch   2 of 2 done",
                  "  changed: 1 button 'Go' -> 'Gone'",
                  "refs 2 now; elements keep their numbers (observe lists them)"], out.lines(chomp: true)
  end

  def test_steps_exit_codes_stopped_lines_and_json
    answer(seen(node("/a", "Go")))
    run_command("observe", "calc")
    steps = [
      { "index" => 0, "action" => "press", "label" => "Go", "status" => "confirmed",
        "verdict" => "confirmed", "detail" => "the app changed" },
      { "index" => 1, "action" => "press", "label" => "Go", "status" => "stopped",
        "verdict" => "unconfirmed", "detail" => "nothing in it changed" }
    ]
    reply = seen(node("/a", "Go"), verdict: "unconfirmed", detail: "step 2: nothing in it changed",
                                   steps: steps, completed: 1, total: 2, changes: [])
    answer(reply)
    code, out, = run_command("steps", "--batch", '[{"action":"press","ref":1},{"action":"press","ref":1}]')
    assert_equal 1, code
    assert_includes out, "step 2 press \"Go\" STOPPED: nothing in it changed"
    assert_includes out, "batch   1 of 2 done"

    refused = [{ "index" => 0, "action" => "press", "label" => "Nope", "status" => "stopped",
                 "verdict" => "refused", "kind" => "stale", "detail" => "no element named \"Nope\"" }]
    reply = seen(node("/a", "Go"), verdict: "refused", kind: "stale",
                                   detail: "step 1: no element named \"Nope\"", steps: refused, completed: 0, total: 1,
                                   changes: [])
    answer(reply)
    code, out, = run_command("steps", "--batch", '[{"action":"press","name":"Nope"}]', "--json")
    assert_equal 3, code
    parsed = JSON.parse(out)
    facts = parsed.values_at("verdict", "completed", "total", "steps")
    assert_equal ["refused", 0, 1, 1], [*facts.first(3), facts.last.length]
    assert_equal 1, parsed["nodes"].first["ref"]
  end

  def test_steps_keep_ref_numbers_and_mask_secrets
    key = "sk-ant-#{"a1B2" * 10}"
    answer(seen(node("/a", "One"), node("/b", "Two")))
    run_command("observe", "calc")
    steps = [{ "index" => 0, "action" => "press", "label" => "Copy #{key}", "status" => "confirmed",
               "verdict" => "confirmed", "detail" => "the app changed" }]
    changes = [{ "kind" => "changed", "path" => "/b", "role" => "button", "from" => "'Two'", "to" => "'Three'" }]
    outcome = { verdict: "confirmed", detail: "1 of 1 steps confirmed", steps: steps,
                completed: 1, total: 1, changes: changes }
    answer(seen(node("/b", "Two"), node("/c", "Three"), **outcome))
    code, out, = run_command("steps", "--batch", '[{"action":"press","ref":2}]')
    assert_equal 0, code
    refute_includes out, key
    assert_match(/⟦secret 1/, out)
    assert_match(/changed: 2 button 'Two' -> 'Three'/, out)
    answer(seen(node("/b", "Two"), node("/c", "Three")))
    _, out, = run_command("observe", "calc", "--json")
    refs = JSON.parse(out)["nodes"].to_h { [_1["name"], _1["ref"]] }
    assert_equal({ "Two" => 2, "Three" => 3 }, refs)
  end

  def test_a_batch_timeout_says_actions_may_have_happened
    answer(seen(node("/a", "Go")))
    guest = atspi(timeout: 5, batch_timeout: 0.3)
    guest.observe("calc")
    File.write(@ssh, "#!/bin/sh\nexec sleep 30\n")
    error = assert_raises(Wrangle::DriverTimeout) { guest.steps([{ "action" => "press", "ref" => 1 }]) }

    assert_match(/may have happened/, error.message)
  end

  # The helper's judgement needs no accessibility bus, so it runs here with the reads faked.
  def test_the_helpers_own_checks
    out, status = Open3.capture2e("python3", File.expand_path("atspi_helper_check.py", __dir__))

    assert_predicate status, :success?, out
  end
end
