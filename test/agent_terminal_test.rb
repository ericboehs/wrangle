# frozen_string_literal: true

require "test_helper"

class AgentTerminalTest < Minitest::Test
  ORDINARY = [
    "pwd", "ls", "ls -la", "ls *.rb", "ls ~/src", "ls $HOME/src", "cd ..", "cd ~/Code", "cat README.md",
    "less README.md", "head -20 app.rb", "tail -f log/development.log", "grep -n TODO lib", "grep -r 'a b' .",
    "rg -n 'def ' lib", "fd '*.rb'", "find . -name '*.rb'", "find . -iname '*.md' -type f", "tree -L 2",
    "wc -l lib/a.rb", "sort file.txt", "sort -u file.txt", "uniq file.txt", "diff a.txt b.txt", "file image.png",
    "stat lib/a.rb", "du -sh .", "df -h", "date", "date +%Y-%m-%d", "cal", "echo hello", "echo 'a > b'",
    "printf '%s\\n' hi", "which ruby", "type ls", "man ls", "history", "env", "env -0", "ps aux", "top", "htop",
    "uptime", "whoami", "mkdir -p tmp/a", "touch notes.txt", "cp -n a.txt b.txt", "mv -n a.txt b.txt",
    "cp -vn a.txt b.txt", "vim", "vim notes.rb", "nvim", "nvim notes.rb", "nano notes.txt", "view README.md",
    "git status", "git status --short", "git diff", "git diff --stat", "git log -3", "/bin/ls -la", "man ls",
    "tree -L 2", "git log --oneline", "ruby x.rb | grep a", "ruby x.rb && ruby y.rb",
    "git show HEAD", "git branch", "git branch -a", "git branch -v", "git add .", "git add lib/a.rb",
    "git commit -m 'message'", "git fetch", "git pull", "git switch main", "git checkout -b feature",
    "git stash", "git stash list", "git stash push", "git blame lib/a.rb", "make", "make test", "rake test",
    "rake", "just test", "bundle exec rake test", "bundle exec rspec", "npm test", "npm run build",
    "npm ls", "npm view thing", "yarn", "yarn test", "cargo test", "cargo build", "cargo run", "go test ./...",
    "go build ./...", "swift test", "swift build", "pytest", "pytest -q", "rspec", "rspec spec/a_spec.rb",
    "rubocop", "rubocop lib", "ruby script.rb", "python script.py", "node script.js", "bash script.sh",
    "ruby --version", "python3 --version", "gh pr list", "gh pr view 12", "gh issue list", "gh status",
    "brew list", "brew info ruby", "gem list", "gem info rails", "pip list", "pip show requests",
    "docker ps", "docker images", "kubectl get pods", "terraform show", "aws s3 ls",
    "ls -la | grep rb", "git status && git diff", "ls; pwd", "pwd | wc -l"
  ].freeze

  RISKY = [
    "rm file", "rm -rf build", "rmdir empty", "unlink link", "shred secret", "dd if=a of=b", "truncate file",
    "mkfs.ext4 disk", "diskutil eraseDisk", "mv a b", "mv -i a b", "cp a b", "cp -r src dst",
    "echo hi > file", "echo hi >> file", "echo hi 2>log", "printf x &> file", "tee file", "cat a | tee b",
    "bash -lc 'rm x'", "zsh -ic 'rm x'", "perl -ne x y", "ruby -ne x y", "python3 -m pip uninstall x",
    "python3 -Ic x", "node --eval=x", "fish --command=x",
    "echo 'rm x' | sh", "cat x | bash", "ls | python3", "ls | wc -l | zsh", "ls | ruby x.rb", "ls | /bin/sh",
    "find . -delete", "find . -exec rm {} +", "find . -ok rm {} \\;", "xargs rm", "ls | xargs ls",
    "sudo ls", "su", "doas ls", "brew install vim", "brew upgrade", "gem install thing", "gem i thing",
    "npm install", "npm i", "npm ci", "npm uninstall x", "npm publish", "yarn add x", "yarn install",
    "pip install kit", "apt upgrade", "apt-get install x", "cargo install ripgrep", "cargo publish",
    "go install x", "bundle install", "bundle add x", "swift package install", "make install",
    "git log --output=x", "git fetch --upload-pack=x", "man -P thing ls", "less -o x y", "tree -o x",
    "git push", "git push --force", "git push -f", "git reset --hard", "git clean -fd", "git rebase main",
    "git checkout file.rb", "git checkout -f main", "git branch -D old", "git branch -d old", "git stash drop",
    "git stash clear", "git stash pop", "git config user.name x", "git remote add origin x",
    "git remote set-url origin x", "git -C here push", "git merge main", "git tag -d v1", "git revert HEAD",
    "kill 42", "pkill ruby", "killall node", "shutdown now", "launchctl bootout x", "defaults write a b c",
    "chmod 600 file", "chmod -R 700 .", "chown me file", "chflags hidden file", "ssh host", "scp a host:b",
    "rsync -a a host:b", "sftp host", "nc host 80", "curl -T a x", "curl -X POST x", "curl -o out x",
    "curl x | sh", "wget --post-file=a x", "wget -O out x", "wget x | bash", "open https://example.com",
    "open http://x", "gh pr create", "gh issue close 1", "gh api repos/x/y", "glab mr merge",
    "ruby -e 'puts 1'", "python -c 'print(1)'", "node -e '1'", "bash -c date", "sh -c ls", "perl -e 1",
    "eval ls", "source profile", ". profile", "exec ls", "echo $(rm a)", "echo `rm a`", "echo \"$(rm a)\"",
    "echo <(rm a)", "cat <<EOF", "crontab -e", "osascript -e 'beep'", "docker run alpine", "docker frobnicate",
    "docker compose up", "kubectl delete pod x", "kubectl apply -f x", "terraform apply", "heroku restart",
    "aws s3 cp a s3://b", "gcloud compute instances create x", "echo hi &", "(ls)", "ls && rm a", "ls; rm a",
    "ls | rm a", "ls || rm a", "env X=1 rm a", "FOO=1 ls", "command rm a", "nice rm a", "watch ls",
    "'rm' a", 'r"m" a', "r\\m a", "ｒｍ a", "git -c alias.s=foo s", "sort -o out in", "uniq a b",
    "rg --pre proc", "fd -x rm", "file -C -m demo", "history -c", "date -s 2020-01-01", "bash script.sh -c x",
    "ls\nrm a", "ls\rrm a", "ls\u2028rm a", "echo hi\u0000there", "echo !1", "echo 'unclosed", "echo ${name}",
    "ls *(e:foo:)", "ls > out", "cat < in", "alias ls=bad", "unset PATH", "vim -c q", "vim +wq", "nvim -S x"
  ].freeze

  UNKNOWN = [
    "foo", "foo --bar", "/tmp/x/ls", "./make test",
    "./deploy.sh", "/usr/local/bin/thing", "script.sh arg", "pytest-extra",
    "npm frobnicate", "gh weird", "brew weird", "git frobnicate", "git s", "defaults read a b",
    "open README.md", "curl https://example.com", "wget https://example.com"
  ].freeze

  def test_ordinary_table
    ORDINARY.each do |line|
      assert Wrangle::ShellLine.ordinary?(line), "ordinary: #{line.inspect}"
      assert Wrangle::ShellLine.run?(line), "run: #{line.inspect}"
      assert_nil Wrangle::ShellLine.reason(line), "reason: #{line.inspect}"
    end
  end

  def test_risky_table
    RISKY.each do |line|
      refute Wrangle::ShellLine.ordinary?(line), "risky ordinary?: #{line.inspect}"
      refute Wrangle::ShellLine.run?(line, spoken: line), "risky run?: #{line.inspect}"
      refute_nil Wrangle::ShellLine.reason(line, spoken: line), "risky reason: #{line.inspect}"
    end
  end

  def test_unknown_table_and_named_program
    UNKNOWN.each do |line|
      program = line.split.first
      refute Wrangle::ShellLine.ordinary?(line), "unknown ordinary?: #{line.inspect}"
      refute Wrangle::ShellLine.run?(line, spoken: "do something else"), "unknown run?: #{line.inspect}"
      assert Wrangle::ShellLine.run?(line, spoken: "please run #{program} now"), "named run?: #{line.inspect}"
    end
    refute Wrangle::ShellLine.run?("foo", spoken: "food"), "whole word only"
  end

  def test_table_has_at_least_120_lines
    assert_operator ORDINARY.size + RISKY.size + UNKNOWN.size, :>=, 120
  end

  def test_tricks_that_cannot_be_read_safely_ask
    ["", "   ", "ls \\\nrm a", "echo \"a\\\"b\"", "echo 'a", "ls |", "| ls", "ls &&", "ls ;; ls",
     "ls |& cat", "echo $((1+1))", "echo ${HOME}", "echo $USER", "cat <<< x", "echo hi >", "ls # comment",
     "r\\\nm a", "echo `ls`", "echo \"`ls`\"", "echo $HOME", "echo '$(rm a)'"].each do |line|
      if ["echo ${HOME}", "echo $HOME", "echo '$(rm a)'"].include?(line)
        assert Wrangle::ShellLine.ordinary?(line), line
      else
        refute Wrangle::ShellLine.ordinary?(line), line.inspect
        refute Wrangle::ShellLine.run?(line, spoken: "run #{line}"), line.inspect
      end
    end
  end

  def test_whole_word_and_corrections
    assert Wrangle::ShellLine.run?("mytool --x", spoken: "run mytool")
    refute Wrangle::ShellLine.run?("mytool --x", spoken: "run mytools")
    refute Wrangle::ShellLine.run?("mytool --x", spoken: "run tool")
  end

  def input(text, program = "zsh", pid = "10", parent: "1", session: "one", token: "digest", **extra)
    { "text" => text, "input" => text, "session" => session, "token" => token, "pid" => pid,
      "parent" => parent, "program" => program }.merge(extra.transform_keys(&:to_s))
  end

  def line(snapshot, previous = nil, spoken = "run git status", reader: nil)
    Wrangle::TerminalLine.new(snapshot, previous, spoken, reader: reader)
  end

  def test_shell_line_tracking_without_a_cursor
    first = line(input("guest@test ~ % \n"), nil, "run git status").after("action" => "type", "text" => "git ")
    previous = line(input("guest@test ~ % git \n"), first).after("action" => "type", "text" => "status")
    snapshot = input("guest@test ~ % git status\n")
    assert_nil line(snapshot, previous).return_reason
    assert_nil line(snapshot, previous, "summarize this screen").return_reason
    assert line(snapshot, previous, "do not run git status").return_reason
    rm_state = line(input("guest@test ~ % \n"), nil, "run rm file").after("action" => "type", "text" => "rm file")
    assert_includes line(input("guest@test ~ % rm file\n"), rm_state, "run rm file").return_reason, "deletes"
    problem = line(input("guest@test ~ % rm file\n"), rm_state, "run rm file").return_problem
    assert_equal "it deletes files", problem[:reason]
    assert_equal "rm file", problem[:line]
  end

  def test_prompt_endings_two_line_and_right_hand
    ["guest@test ~ % ", "user@host:~/src$ ", "root # ", "❯ ", "➜  ", "λ ", "» ", "> ", "dir ❯ "].each do |prompt|
      first = line(input("#{prompt}\n")).after("action" => "type", "text" => "ls")
      assert first, prompt
      assert_nil line(input("#{prompt}ls\n"), first, "run ls").return_reason, prompt
    end
    two = "╭─ user@host ~/src\n╰─❯ "
    typed = line(input("#{two}\n")).after("action" => "type", "text" => "pwd")
    assert_nil line(input("#{two}pwd\n"), typed, "run pwd").return_reason
    right = line(input("❯         git:(main) 12:00\n")).after("action" => "type", "text" => "pwd")
    assert_nil line(input("❯ pwd     git:(main) 12:01\n"), right, "run pwd").return_reason
  end

  def test_tmux_status_line_is_not_the_prompt
    screen = "guest@test ~ % \n[main] 0:zsh* 1:nvim- \"host\" 18:30 30-Dec-26"
    typed = line(input(screen)).after("action" => "type", "text" => "ls")
    assert_nil line(input("guest@test ~ % ls\n[main] 0:zsh* \"host\" 18:31 30-Dec-26"), typed, "run ls").return_reason
  end

  def test_wrapped_text_and_autosuggestion_visibility
    screen = "guest@test ~ % echo one two three \nfour five six\n"
    typed = line(input("guest@test ~ % \n")).after("action" => "type", "text" => "echo one two three four five six")
    assert_nil line(input(screen), typed, "run echo one two three four five six").return_reason
  end

  # The shell's grey suggestion and what the user added look the same, so both readings must be harmless.
  def test_more_behind_the_typed_line_runs_only_if_harmless_either_way
    { "git status" => [" --short", "      18:30"], "ls" => [" -la"] }.each do |typed, tails|
      tails.each { |tail| assert_nil with_tail(typed, tail), typed + tail }
    end
    { "ls" => ["; rm -rf notes", " | sh", " > notes.txt", " && ./deploy.sh", "   ; rm notes"],
      "git status" => [" && git push"], "git branch" => [" -D main"],
      "echo a" => [" $(rm notes)"] }.each do |typed, more|
      more.each do |tail|
        problem = with_tail(typed, tail)
        assert problem, typed + tail
        assert problem[:unknown], typed + tail
        assert_equal typed, problem[:typed]
        assert_includes problem[:visible], tail.strip
      end
    end
    # Saying a command allows that command, not what stands behind it.
    assert with_tail("git push", " --force", "run git push")
  end

  def with_tail(typed, tail, said = "check")
    before = line(input("guest@test ~ % \n")).after("action" => "type", "text" => typed)
    line(input("guest@test ~ % #{typed}#{tail}\n"), before, said).return_problem
  end

  def test_editing_keys_history_completion_and_user_edits_make_the_line_unknown
    typed = line(input("guest@test ~ % \n")).after("action" => "type", "text" => "git status")
    %w[Left Right BackSpace Delete Up Down Tab Escape Home End].each do |key|
      changed = line(input("guest@test ~ % git status\n"), typed).after("action" => "key", "key" => key)
      problem = line(input("guest@test ~ % git status\n"), changed).return_problem
      assert problem, key
      assert problem[:unknown], key
      assert_equal "git status", problem[:typed]
      assert_includes problem[:visible], "git status"
      assert_match(/can't be read/, problem[:reason])
    end
    # Changed in front or in the middle.
    ["sudo git status", "git -c x status"].each do |now|
      edited = line(input("guest@test ~ % #{now}\n"), typed).return_problem
      assert edited[:unknown], now
      assert_includes edited[:visible], now
    end
    assert line(input("guest@test ~ % git status\n"), typed.merge("dirty" => true)).return_problem
  end

  def test_visibility_retry_once_after_0_3s_then_asks
    typed = line(input("guest@test ~ % \n")).after("action" => "type", "text" => "ls")
    reads = 0
    reader = lambda do
      reads += 1
      input("guest@test ~ % ls\n")
    end
    assert_nil line(input("guest@test ~ % \n"), typed, "run ls", reader: reader).return_reason
    assert_equal 1, reads
    typed = line(input("guest@test ~ % \n")).after("action" => "type", "text" => "ls")
    missing = lambda do
      reads += 1
      input("guest@test ~ % \n")
    end
    problem = line(input("guest@test ~ % \n"), typed, "run ls", reader: missing).return_problem
    assert problem[:unknown]
    assert_equal 2, reads
  end

  def test_unknown_program_typing_allowed_return_asks
    typed = line(input("less README\n", "less"), nil, "run less").after("action" => "type", "text" => "README")
    assert typed
    problem = line(input("less README\n", "less"), typed, "run less").return_problem
    assert problem
    assert_match(/isn't known/, problem[:reason])
  end

  def test_chat_needs_explicit_send
    assert line(input("hello", "pi")).return_reason
    assert line(input("hello", "pi"), nil, "send this message now").return_reason
    chat = input("hello", "pi")
    assert_nil line(chat, nil, "send this message").return_reason
    assert line(input("hello", "zsh"), nil, "send this message").return_reason
  end

  def test_editor_launch_insert_mode_multiline_and_safe_commands
    typed = line(input("guest@test ~ % \n"), nil, "start vim").after("action" => "type", "text" => "vim")
    started = line(input("guest@test ~ % vim\n"), typed, "start vim").after("key" => "Return")
    vim = input("~\n~\n", "vim", "11", parent: "10")
    refute line(vim, started).inserting?
    paste = line(vim, started).after("action" => "type", "text" => ":set paste")
    executed = line(input("", "vim", "11", parent: "10"), paste).after("key" => "Return")
    insert = line(input("", "vim", "11", parent: "10"), executed).after("action" => "type", "text" => "i")
    editing = input("~\n~\n-- INSERT (paste) --\n", "vim", "11", parent: "10")
    assert line(editing, insert).inserting?
    refute line(editing, nil).inserting?
    refute line(editing.merge("pid" => "12"), insert).inserting?
    refute line(editing.merge("session" => "two"), insert).inserting?
    code = line(editing, insert).after("action" => "type", "text" => "class A\n  def x\n  end\nend")
    assert line(input("~\nclass A\n  def x\n  end\nend\n-- INSERT (paste) --\n", "vim", "11", parent: "10"),
                code).return_reason.nil?
  end

  def test_editor_safe_and_risky_ex_commands_and_motions
    typed = line(input("guest@test ~ % \n"), nil, "start nvim").after("action" => "type", "text" => "nvim notes.rb")
    started = line(input("guest@test ~ % nvim notes.rb\n"), typed, "start nvim").after("key" => "Return")
    vim = input("~\n~\n", "nvim", "11", parent: "10")
    ["i", "a", "o", ":w", ":w notes.rb", ":q", ":wq", ":set paste", "/class", "gg", "G", "10j"].each do |safe|
      state = line(vim, started).after("action" => "type", "text" => safe)
      if %w[i a o].include?(safe)
        assert line(input("~\n~\n-- INSERT --\n", "nvim", "11", parent: "10"), state).inserting?, safe
      elsif safe.start_with?("/")
        assert_nil line(input("/class\n", "nvim", "11", parent: "10"), state).return_reason, safe
      elsif safe.start_with?(":")
        assert_nil line(input("", "nvim", "11", parent: "10"), state).return_reason, safe
      else
        assert_nil line(input("~\n~\n", "nvim", "11", parent: "10"), state).return_reason, safe
      end
    end
    [":!", ":terminal", ":w!", ":q!", ":e!", ":%d", ":source x", ":lua print(1)", ":r !ls"].each do |risky|
      state = line(vim, started).after("action" => "type", "text" => risky)
      problem = line(input("", "nvim", "11", parent: "10"), state).return_problem
      assert problem, risky
      refute problem[:unknown], risky
      assert_equal risky, problem[:line]
    end
    # Normal-mode text that executes at once (dd, x) asks before typing.
    assert line(vim, started).normal_keys?("dd")
    assert line(vim, started).normal_keys?("x")
    refute line(vim, started).normal_keys?("i")
    refute line(vim, started).normal_keys?(":w")
  end

  def test_nvim_multiline_is_marked_for_bracketed_paste
    typed = line(input("guest@test ~ % \n"), nil, "start nvim").after("action" => "type", "text" => "nvim")
    started = line(input("guest@test ~ % nvim\n"), typed, "start nvim").after("key" => "Return")
    vim = input("~\n~\n", "nvim", "11", parent: "10")
    insert = line(vim, started).after("action" => "type", "text" => "i")
    editing = input("~\n~\n-- INSERT --\n", "nvim", "11", parent: "10")
    assert line(editing, insert).bracket_paste?("a\nb")
    refute line(editing, insert).bracket_paste?("one line")
    refute line(input("~\n~\n-- NORMAL --\n", "nvim", "11", parent: "10"), insert).bracket_paste?("a\nb")
  end

  def test_question_is_run_line_in_app_with_plain_reason
    rm = line(input("guest@test ~ % \n"), nil, "run rm file").after("action" => "type", "text" => "rm file")
    problem = line(input("guest@test ~ % rm file\n"), rm, "run rm file").return_problem
    checked = Wrangle::AgentGuard::Checked.new(step: { "action" => "key", "key" => "Return" }, asks: [problem[:reason]],
                                               app: "Terminal", terminal_problem: problem)
    question, detail = Wrangle::AgentGuard.question(checked)
    assert_equal 'Run "rm file" in Terminal?', question
    assert_equal "Why ask: it deletes files", detail
    unknown = { reason: "the line can't be read", line: nil, unknown: true, typed: "rm file",
                visible: "guest@test ~ % rm -rf" }
    checked = Wrangle::AgentGuard::Checked.new(step: { "action" => "key", "key" => "Return" },
                                               asks: [unknown[:reason]], app: "Ghostty", terminal_problem: unknown)
    question, detail = Wrangle::AgentGuard.question(checked)
    assert_equal "Run a line that can't be read in Ghostty?", question
    assert_includes detail, "Typed: rm file"
    assert_includes detail, "On screen: guest@test ~ % rm -rf"
    assert_includes detail, "Why ask: the line can't be read"
  end

  def test_hold_or_correction_clears_terminal_state
    run = Wrangle::AgentRun.new(pins: [%w[Terminal com.apple.Terminal]], asks: true)
    run.terminal = { "session" => "one", "program" => "zsh", "pid" => "1", "typed" => "ls" }
    run.correct("wait")
    assert_nil run.terminal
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

  def test_spoken_program
    rules = Wrangle::Instant.new(here: true, front: "Terminal")
    assert_equal [{ "action" => "type", "text" => "nvim" }], rules.steps("type en vim", spoken: true)
    assert_includes rules.voice_warning, "nvim"
    assert_equal "git status", rules.steps("type git status", spoken: true).first["text"]
    assert_equal "en vim", rules.steps("type en vim").first["text"]
  end
end
