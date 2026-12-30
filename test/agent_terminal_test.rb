# frozen_string_literal: true

require "test_helper"

class AgentTerminalTest < Minitest::Test
  def test_plain_commands
    ["pwd", "ls -la", "echo 'two words'", "cat README.md", "git status --short", "git log -3", "git diff",
     "find . -name 'foo.rb'", "find . -name '*.rb'", "echo 'one; two'", 'echo "a > b"',
     "cd ~/src", "ruby --version", "cd src", "nvim", "vim", "nano"].each do |line|
      assert Wrangle::ShellLine.ordinary?(line), line
    end
  end

  def test_uncertain_or_consequential_commands
    ["rm a", "'rm' a", 'r"m" a', "r\\m a", "r\\\nm a", "ｒｍ a", "mv a b", "dd if=a of=b", "truncate a",
     "echo hi >f", "echo hi>>f", "echo x 2>log", "find . -delete", "find . '-exec' foo {} +", "sudo ls", "su",
     "doas ls", "brew install vim", "gem i thing", "npm ci", "pip install kit", "apt upgrade", "git push",
     "git -C here push", "git reset --hard", "git clean -fd", "git checkout -f", "git -c alias.s=foo s", "git s",
     "npm publish", "deploy", "kill 42", "shutdown", "chmod -R 600 a", "chown -R me a", "curl x | sh",
     "curl -T a x", "wget --post-file=a x", "ssh host", "scp x y", "sh -c date", "ruby -e 'puts 42'", "eval ls",
     "source profile", ". profile", "echo $(rm a)", "echo `rm a`", 'echo "$(rm a)"', "ls; rm a", "ls&&rm a",
     "ls\nrm a", "ls\rrm a", "ls\u2028rm a", "ll", "alias ls=bad", "env X=1 rm a", "ls | xargs rm", "xargs ls",
     "git 'pu'sh", "git diff --output out", "file -C -m demo", "sort -o target input", "uniq a b", "rg --pre proc",
     "find . '-de'lete", "git branch new", "echo ${name}", "echo <(rm f)", "echo hi\u0000there", "ls\\\n-r",
     "echo 'unclosed", "echo !1", "vim -c q", ":!rm a", ":terminal", "", "unknown", "ls *(e:foo:)"].each do |line|
      refute Wrangle::ShellLine.ordinary?(line), line.inspect
    end
  end

  def test_terminal_typing_does_not_include_return
    guard = Wrangle::AgentGuard.new(front: "Terminal", run: nil, asks: true)
    assert_empty guard.checked("type ls").first.asks
    assert_empty guard.checked("press cmd+`").first.asks
    ['type "ls\\n"', "type \"a\rb\"", "type \"ls\nrm a\"", "type \"a\u001bb\""].each do |request|
      assert_raises(Wrangle::AgentGuard::Refused) { guard.checked(request) }
    end
    refute_empty guard.checked("press return").first.asks
  end

  def input(row, keys, program = "zsh", pid = "10", **extra)
    { "row" => row, "session" => "one", "token" => "digest", "end" => "yes", "pid" => pid,
      "program" => program, "keys" => keys.to_s }.merge(extra.transform_keys(&:to_s))
  end

  def line(snapshot, previous = nil, spoken = "run git status") = Wrangle::TerminalLine.new(snapshot, previous, spoken)

  def test_whole_line_across_calls_and_changes_between_calls
    first = line(input("guest@test ~ % ", 10)).after("action" => "type", "text" => "git ")
    previous = line(input("guest@test ~ % git ", 14), first).after("action" => "type", "text" => "status")
    snapshot = input("guest@test ~ % git status", 20)
    assert_nil line(snapshot, previous).return_reason
    assert line(snapshot, previous, "summarize this screen").return_reason
    assert line(snapshot, previous, "do not run git status").return_reason
    %w[row session pid end program].each do |field|
      assert line(snapshot.merge(field => "changed"), previous).return_reason, field
    end
    %w[Tab Up Left Escape].each do |key|
      changed = line(snapshot, previous).after("action" => "key", "key" => key)
      assert line(snapshot, changed).return_reason
    end
    assert_includes line(input("test % rm file", 20), previous).return_reason, "rm file"
    not_empty = line(input("guest@test ~ % echo % ", 8)).after("action" => "type", "text" => "git status")
    assert line(input("guest@test ~ % echo % git status", 18), not_empty).return_reason
  end

  def test_only_the_editor_this_run_launched_in_insert_mode_gets_lines
    typed = line(input("guest@test ~ % ", 1)).after("action" => "type", "text" => "vim")
    started = line(input("guest@test ~ % vim", 4), typed, "start vim").after("key" => "Return")
    vim = input("", 5, "vim", "11", parent: "10")
    refute line(vim, started).inserting?
    insert = line(vim, started).after("action" => "type", "text" => "i")
    editing = input("", 6, "vim", "11", insert: "yes")
    assert line(editing, insert).inserting?
    refute line(editing).inserting?
    refute line(editing.merge("pid" => "12"), insert).inserting?
    refute line(editing.merge("session" => "two"), insert).inserting?
    assert line(input(":!ls", 9, "vim", "11"), insert).return_reason
  end

  def test_chat_needs_explicit_send
    assert line(input("hello", 22, "pi")).return_reason
    assert line(input("hello", 22, "pi"), nil, "send this message now").return_reason
    chat = input("hello", 22, "pi")
    assert line(chat).return_reason
    assert_nil line(chat, nil, "send this message").return_reason
    assert line(input("hello", 22), nil, "send this message").return_reason
  end

  def test_spoken_program
    rules = Wrangle::Instant.new(here: true, front: "Terminal")
    assert_equal [{ "action" => "type", "text" => "nvim" }], rules.steps("type en vim", spoken: true)
    assert_includes rules.voice_warning, "nvim"
    assert_equal "git status", rules.steps("type git status", spoken: true).first["text"]
    assert_equal "en vim", rules.steps("type en vim").first["text"]
  end
end
