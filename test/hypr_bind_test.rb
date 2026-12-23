# frozen_string_literal: true

require "test_helper"

# Keys Wrangle Voice binds at runtime, with hyprctl replaced.
class HyprBindTest < Minitest::Test
  def hyprctl(binds: "[]", eval_ok: true)
    calls = []
    run = lambda do |*command, input: ""| # rubocop:disable Lint/UnusedBlockArgument -- Hyprland::RUN's signature
      calls << command
      case command[1]
      when "binds" then [binds, true]
      when "eval" then eval_ok ? ["", true] : ["unknown request", false]
      else ["ok", true]
      end
    end
    [run, calls]
  end

  def test_lua_first
    run, calls = hyprctl
    key = Wrangle::HyprBind.new("ctrl+alt+space", "/usr/bin/ruby /x/wrangle voice toggle", run:)
    assert key.bind
    assert key.bound?
    assert key.bind, "binding twice does nothing"
    key.unbind
    key.unbind
    assert_equal [%w[hyprctl binds -j],
                  ["hyprctl", "eval",
                   'hl.bind("CTRL + ALT + SPACE", hl.dsp.exec_cmd("/usr/bin/ruby /x/wrangle voice toggle"))'],
                  ["hyprctl", "eval", 'hl.unbind("CTRL + ALT + SPACE")']], calls
  end

  def test_older_hyprland_takes_a_keyword
    run, calls = hyprctl(eval_ok: false)
    key = Wrangle::HyprBind.new("escape", "wrangle voice escape", run:)
    assert key.bind
    key.unbind
    assert_includes calls, ["hyprctl", "keyword", "bind", ", ESCAPE, exec, wrangle voice escape"]
    assert_includes calls, ["hyprctl", "keyword", "unbind", ", ESCAPE"]
  end

  def test_a_key_someone_else_bound_is_left_alone
    taken = JSON.generate([{ "modmask" => 0, "key" => "Escape", "submap" => "" }])
    run, calls = hyprctl(binds: taken)
    key = Wrangle::HyprBind.new("escape", "x", run:)
    refute key.bind
    key.unbind
    assert_equal 1, calls.length

    in_submap = JSON.generate([{ "modmask" => 12, "key" => "SPACE", "submap" => "resize" },
                               { "modmask" => 64, "key" => "SPACE", "submap" => "" }])
    run, = hyprctl(binds: in_submap)
    assert Wrangle::HyprBind.new("ctrl+alt+space", "x", run:).bind
  end

  def test_the_line_for_the_users_config
    assert_equal 'o.bind("CTRL + ALT + SPACE", "Wrangle Voice", "wrangle voice toggle")',
                 Wrangle::HyprBind.line("ctrl+alt+space", "wrangle voice toggle")
    assert_equal "bind = SUPER SHIFT, V, exec, wrangle voice toggle",
                 Wrangle::HyprBind.line("cmd+shift+v", "wrangle voice toggle", lua: false)
    assert_equal '"a \\"b\\" \\\\c"', Wrangle::HyprBind.lua_string('a "b" \\c')
    assert_raises(ArgumentError) { Wrangle::HyprBind.parse("hyper+x") }
    assert_raises(ArgumentError) { Wrangle::HyprBind.parse("") }
  end

  def test_without_hyprctl_nothing_is_bound
    run = ->(*_command, **_input) { raise Wrangle::DriverUnavailable, "hyprctl is not installed" }
    refute Wrangle::HyprBind.new("escape", "x", run:).bind
  end
end
