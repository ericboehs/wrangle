# frozen_string_literal: true

require "test_helper"
require "open3"

# The Linux voice panel: its Ruby side with a stand-in for Python, and the Python side's own checks.
class VoiceHudTest < Minitest::Test
  FAKE = <<~SH
    #!/bin/sh
    echo "$LD_PRELOAD $*" > "$(dirname "$0")/args"
    echo ready
    while read -r line; do
      echo "$line" >> "$(dirname "$0")/said"
      case "$line" in *hide*) echo "hidden $(echo "$line" | tr -dc 0-9)" ;; esac
    done
  SH

  def test_messages_and_waiting_until_it_is_gone
    Dir.mktmpdir do |dir|
      python = File.join(dir, "python")
      File.write(python, FAKE)
      File.chmod(0o755, python)
      hud = Wrangle::VoiceHud.new(levels: "/run/l.sock", python:, library: "/usr/lib/libgtk4-layer-shell.so")
      assert hud.start
      hud.show(:ask, "Click “Delete”", detail: "In Ghostty", hint: "Tap")
      hud.hide(wait: true)
      hud.hide
      hud.close
      assert_equal "/usr/lib/libgtk4-layer-shell.so #{Wrangle::VoiceHud::SCRIPT} --levels /run/l.sock",
                   File.read(File.join(dir, "args")).strip
      said = File.readlines(File.join(dir, "said"), encoding: "UTF-8").map { JSON.parse(_1) }
      assert_equal [{ "show" => { "style" => "ask", "title" => "Click “Delete”", "detail" => "In Ghostty",
                                  "hint" => "Tap" } }, { "hide" => 1 }, { "hide" => 2 }], said
    end
  end

  def test_without_the_layer_shell_it_says_what_to_install
    hud = Wrangle::VoiceHud.new(library: nil)
    refute hud.start
    assert_match(/gtk4-layer-shell/, hud.problem)
    hud.show(:done, "x")
    hud.hide(wait: true)
    hud.close
    assert_equal "off", Wrangle::VoiceHud.check(python: "/nowhere/python3").first
  end

  def test_python_checks
    skip "needs python3" unless system("python3", "--version", out: File::NULL, err: File::NULL)

    output, status = Open3.capture2e("python3", File.expand_path("voice_hud_check.py", __dir__))
    assert status.success?, output
  end
end
