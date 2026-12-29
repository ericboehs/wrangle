# frozen_string_literal: true

require_relative "test_helper"
require_relative "../bench/run"

# `--vm qemu:omarchy`: the Linux guest is reached over VNC, CDP and ssh, and no path may fall back to
# this Mac's own Safari or to a Tart VM.
class BenchOmarchyTest < Minitest::Test
  include Bench

  VARS = %w[WRANGLE_VM WRANGLE_VNC_USERNAME WRANGLE_VNC_CLIPBOARD_CMD WRANGLE_VNC_GROUNDER].freeze

  def setup
    @old = VARS.to_h { [_1, ENV.fetch(_1, nil)] }
    ENV["WRANGLE_VM"] = "qemu:omarchy"
    @ran = []
    ran = @ran
    define_singleton_method(:sh) { |*args, **opts| ran << [args, opts] and ["", 0] }
  end

  def teardown = @old.each { |key, value| ENV[key] = value }

  def task
    { "id" => "password-game", "url" => "https://neal.fun/password-game/", "keep_open" => true, "goal" => "Play." }
  end

  def test_it_is_not_a_tart_vm
    assert omarchy?
    assert_nil vm
    ENV["WRANGLE_VM"] = "wrangle-bench"

    # Private here, which refute_predicate accepts only in newer Minitest versions.
    refute omarchy?
    assert_equal "wrangle-bench", vm
  end

  def test_the_page_opens_in_the_guests_chromium_under_a_separate_home
    open_vnc_task(task, "http://127.0.0.1:8766")
    args, opts = @ran.first

    assert_equal %w[--backend cdp --cdp 127.0.0.1:9333], args[args.index("--backend"), 4]
    assert_equal OmarchyGuest::HOME, opts[:env]["WRANGLE_HOME"]
    assert_equal "127.0.0.1:9333", opts[:env]["WRANGLE_CDP"]
  end

  def test_scoring_never_looks_for_the_game_in_host_safari
    assert_nil password_game_window_text
    assert_empty @ran
  end

  def test_vnc_env_replaces_settings_left_from_a_mac_run
    ENV["WRANGLE_VNC_USERNAME"] = "admin"
    ENV["WRANGLE_VNC_CLIPBOARD_CMD"] = "tart exec -i wrangle-bench pbcopy"
    ENV["WRANGLE_VNC_GROUNDER"] = "http://127.0.0.1:8090/v1"
    env = vnc_env(task, false)

    assert_equal "127.0.0.1:5912", env["WRANGLE_VNC"]
    assert env.key?("WRANGLE_VNC_USERNAME")
    assert_nil env["WRANGLE_VNC_USERNAME"], "nil unsets it in the child"
    assert_match(/wl-copy/, env["WRANGLE_VNC_CLIPBOARD_CMD"])
    refute_match(/tart/, env["WRANGLE_VNC_CLIPBOARD_CMD"])
    assert_equal "http://127.0.0.1:8090/v1", env["WRANGLE_VNC_GROUNDER"]
  end

  def test_the_prompt_uses_the_linux_desktops_words
    prompt = stepper_vnc_prompt(task, "http://127.0.0.1:8766")

    assert_match(/Chromium on a remote Linux desktop/, prompt)
    assert_match(/ctrl\+n first/, prompt)
    refute_match(/cmd\+[nlwr]|Spotlight|remote macOS/, prompt)
  end

  def test_zoom_resets_with_ctrl
    reset_vnc_zoom({})

    assert_equal %w[vnc key ctrl+0], @ran.first.first.last(3)
  end

  def test_other_runners_and_tasks_are_refused
    assert_raises(OptionParser::InvalidArgument) { check_omarchy_options({ runner: "stepper", only: ["password-game"] }) }
    assert_raises(OptionParser::InvalidArgument) { check_omarchy_options({ runner: "stepper-vnc", only: nil }) }
  end
end
