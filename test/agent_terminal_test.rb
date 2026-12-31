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
    "npm ls", "npm view thing", "yarn test", "cargo test", "cargo build", "cargo run", "go test ./...",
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
    "defaults read a b", "open README.md", "curl https://example.com", "wget --spider https://example.com"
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

  def test_shell_line_more_safe_and_risky_branches
    assert Wrangle::ShellLine.ordinary?('echo "$HOME"')
    assert_equal "it expands variables or runs a command", Wrangle::ShellLine.reason('echo "$USER"')
    assert_equal "it has an unclosed quote", Wrangle::ShellLine.reason('echo "abc')
    assert_equal "it redirects input", Wrangle::ShellLine.reason("cat <> notes.txt")
    assert_equal "it runs a variable as a command", Wrangle::ShellLine.reason("$HOME/bin/tool")
    assert_equal "it runs a file chosen by the shell", Wrangle::ShellLine.reason("*.txt")
    verdict = Wrangle::ShellLine.verdict("FOO=1")
    assert_equal :unknown, verdict.kind
    assert_equal "it sets variables", verdict.reason
    assert_nil verdict.program
    assert_equal "it sets variables or runs another command", Wrangle::ShellLine.reason("env rm notes.txt")
    assert_equal "it changes branches", Wrangle::ShellLine.reason("git branch topic")
    assert_equal "it may install or change something", Wrangle::ShellLine.reason("apt purge notes")
    assert_equal "it may install or change something", Wrangle::ShellLine.reason("dnf clean all")
    assert_equal "Wrangle doesn't know what -f does there", Wrangle::ShellLine.reason("git switch -f main")
    assert Wrangle::ShellLine.ordinary?("git remote -v")
    assert_equal "Wrangle doesn't know what -X does there", Wrangle::ShellLine.reason("gh pr list -X POST")
    assert_equal "it may install or change something", Wrangle::ShellLine.reason("npm exec foo")
    assert_equal "it runs code from the command line", Wrangle::ShellLine.reason("bash -c ls")
    assert Wrangle::ShellLine.ordinary?("ruby")
    assert_equal "it changes the clock", Wrangle::ShellLine.reason("date 010100002026")
    assert Wrangle::ShellLine.ordinary?("docker help")
    assert Wrangle::ShellLine.ordinary?("docker")
    unknown = Wrangle::ShellLine.verdict("mytool; othertool", spoken: "run mytool")
    assert_equal :unknown, unknown.kind
    assert_equal "othertool", unknown.program
    assert_equal "it is not complete", Wrangle::ShellLine.reason("git -C")
    refute Wrangle::ShellLine.run?("git -C")
  end

  def test_package_manager_reads_run_and_other_subcommands_ask
    ["brew config", "gem search rails", "npm start", "pnpm test", "yarn lint", "pip3 list",
     "bundle list", "cargo bench", "go env", "swift run", "apt list --installed",
     "yum info bash", "dnf search editor", "apk info curl"].each do |line|
      assert Wrangle::ShellLine.ordinary?(line), line
    end
    ["brew frobnicate", "gem frobnicate", "npm frobnicate", "pnpm frobnicate", "pip frobnicate",
     "bundle frobnicate", "cargo frobnicate", "go frobnicate", "swift frobnicate", "apt frobnicate",
     "yum frobnicate", "dnf frobnicate", "apk frobnicate", "pacman frobnicate"].each do |line|
      assert_equal "it may install or change something", Wrangle::ShellLine.reason(line), line
      # Naming a program is not naming what it does.
      refute Wrangle::ShellLine.run?(line, spoken: "run #{line.split.first}"), line
    end
  end

  # Each of these once ran without a question: their harm is in an option, or in where a word stands.
  HIDDEN = [
    "sort --output=out in", "sort --out=out in", "sort --compress-program=sh in", "fd --exec=rm", "fd --exec-batch=rm",
    "fd -Hx rm", "rg --hostname-bin=sh foo", "rg -z foo", "history -w /tmp/x", "history -a", "env --split-string=ls",
    "env -S ls", "tree -R -H . -L 2 -o x", "man --pager=sh ls", "less -Oout x", "file --compile",
    "rubocop -A", "rubocop -a", "rubocop --autocorrect-all", "rubocop -o out", "rubocop -r ./x.rb", "rubocop --init",
    "rubocop -c other.yml", "rspec -r ./x.rb", "rspec --out out", "rspec -o out", "rspec --init",
    "pytest --basetemp=x", "pytest --junitxml=x", "pytest -p thing", "pytest --override-ini=x=y", "pytest -c other.ini",
    "yarn", "bundle", "yarn config set a b", "yarn cache clean", "yarn dlx thing", "yarn node -e 1", "yarn sh",
    "yarn --cwd . exec sh", "yarn plugin import x", "yarn set version x", "yarn up x", "yarn workspaces focus",
    "npm audit fix", "npm audit fix --force", "pnpm audit --fix", "npm test --script-shell=sh", "npm run deploy:live",
    "npm run db-reset", "npm --prefix ../x test", "bundle --quiet exec ruby -e 1", "bundle exec ruby -e 1",
    "bundle exec rubocop -A", "bundle --gemfile=x exec ls", "pip list --python x", "pip list --log x",
    "cargo build --config=build.x", "cargo test --config x", "cargo run --manifest-path x", "cargo +nightly build",
    "go env -w A=b", "go test -exec sh ./...", "go build -toolexec sh .", "go vet -vettool=sh", "go build -o x .",
    "go run example.com/x@latest", "swift build --package-path x", "swift test --package-path x",
    "pacman -Syu --noconfirm", "pacman -Sc", "ruby -i -p x.rb notes", "ruby -ip x.rb notes", "ruby -I. x.rb",
    "perl -i -p x.pl notes", "perl -Mthing x.pl", "lua -l thing x.lua", "lua -lthing x.lua", "node -r ./x.js y.js",
    "node --require=./x.js y.js", "node --import ./x.mjs y.js", "node --loader ./x.mjs y.js", "node --run build",
    "bash --init-file x -i", "bash --rcfile x -i", "zsh -i", "php -d a=b x.php", "php -R x", "php -S 0.0.0.0:80",
    "rake -e x", "rake -r ./x", "rake -f x", "make -f x", "make --eval=x", "make SHELL=./x", "make -C ../x",
    "rake db:drop", "make clean", "just -f x", "git branch --set-upstream-to=origin/main",
    "git branch --unset-upstream", "git switch -C main", "git commit --amend", "git commit --no-verify -m x",
    "git log --outp=x", "git --git-dir=x status", "git -p log", "git pull https://example.com/x", "git pull ../x",
    "git fetch git@example.com:x", "git bisect run sh", "git stash branch x", "git checkout -b", "git frobnicate",
    "cp -n -f a b", "mv -nf a b", "cp --no-clobber -f a b", "cp -n -t x a", "docker run alpine help",
    "docker run x --help", "kubectl patch pod list", "helm rollback list", "kubectl --kubeconfig get delete pod",
    "kubectl get secret -o yaml", "gh auth status --show-token", "gh auth token", "gh release download", "gh weird",
    "curl -sO x", "curl -oout x", "curl -K x", "wget x", "vim -s x", "vim -es x", "nvim -l x", "nvim --headless",
    "nano -s x", "date --set=x"
  ].freeze

  EVERYDAY = [
    "git log --oneline -5", "git log --since=yesterday --author=Rose", "git diff HEAD~1 -- lib", "git diff --cached",
    "git show --stat HEAD", "git commit -am 'x'", "git pull --rebase", "git fetch origin main",
    "git switch -c blue-river", "git switch -", "git stash -u", "git stash show -p", "git branch -vv",
    "ls -lah | sort -rn", "sort -k2 -t: a", "tree -L 3 -a", "man 5 crontab", "rg -n --hidden -g '*.rb' x",
    "fd -e rb x", "file -b x",
    "bundle exec rspec spec/x_spec.rb:12 --format documentation", "bundle exec rubocop lib", "rspec -fd", "pytest -xvs",
    "pytest -k name --tb=short", "npm run build --silent", "npm test -- --watch", "yarn run lint", "yarn build",
    "npm audit", "cargo test --release -- --nocapture", "cargo build -p x", "go test -run TestX -v ./...",
    "go build ./...", "swift test --filter X", "swift build -c release", "make -j4", "make test V=1",
    "rake test TEST=test/x_test.rb", "rake -T", "ruby -w x.rb -o y", "python3 -u x.py --out y", "node --test x.js",
    "bash -x x.sh", "docker compose ps", "docker logs x", "docker volume ls", "kubectl get pods", "aws s3 ls",
    "gh pr view 12 --comments", "gh pr checks 12", "gh run view 5 --log", "gh pr list --author Rose -L 5",
    "vim -R x", "nvim x y", "brew --version", "cp -nr a b", "date -u +%F"
  ].freeze

  def test_harm_in_an_option_or_in_the_place_of_a_word_asks
    HIDDEN.each { refute Wrangle::ShellLine.ordinary?(_1), _1 }
    # Nor does it help to have named the program.
    named = HIDDEN.select { Wrangle::ShellLine.run?(_1, spoken: "use #{_1.split.first}") }
    assert_empty named
  end

  def test_everyday_options_need_no_question
    asked = EVERYDAY.reject { Wrangle::ShellLine.ordinary?(_1) }
    assert_empty(asked.map { "#{_1}: #{Wrangle::ShellLine.reason(_1)}" })
  end

  def test_terminal_line_read_handles_output_failure_and_bad_json
    Dir.mktmpdir do |dir|
      good = File.join(dir, "good")
      File.write(good, "#!/bin/sh\nprintf '%s' '{\"token\":\"digest\"}'\n")
      File.chmod(0o755, good)
      with_vnc_binary(good) do
        assert_equal({ "token" => "digest" }, Wrangle::TerminalLine.read)
      end
      bad = File.join(dir, "bad")
      File.write(bad, "#!/bin/sh\nprintf '%s' 'not json'\n")
      File.chmod(0o755, bad)
      with_vnc_binary(bad) do
        assert_equal({}, Wrangle::TerminalLine.read)
      end
      failed = File.join(dir, "failed")
      File.write(failed, "#!/bin/sh\nprintf '%s' '{\"token\":\"digest\"}'\nexit 1\n")
      File.chmod(0o755, failed)
      with_vnc_binary(failed) do
        assert_equal({}, Wrangle::TerminalLine.read)
      end
      with_vnc_binary(File.join(dir, "missing")) do
        assert_equal({}, Wrangle::TerminalLine.read)
      end
    end
  end

  def test_terminal_line_without_token_non_shell_and_row_fallback
    assert_nil line({}, nil).after("action" => "key", "key" => "a")
    assert_equal "the line can't be read", line({}, nil).return_reason
    assert_equal "the line can't be read", Wrangle::TerminalLine.new("bad", nil, "").return_reason
    assert_nil line(input("", "zsh", row: "guest@test ~ % \n")).return_reason
    chat = line(input("hello", "pi"))
    assert_equal true, chat.after("action" => "key", "key" => "a")["dirty"]
    assert_equal "", chat.after("action" => "key", "key" => "Return")["typed"]
    assert_equal true, line(input("hello", "pi")).after("action" => "type", "text" => " there")["dirty"]
  end

  def terminal_run(snapshot)
    run = Wrangle::AgentRun.new(pins: [%w[Terminal com.apple.Terminal]], asks: true)
    Wrangle::AgentGuard.new(front: "Terminal", run: run, asks: true, input: -> { snapshot })
  end

  def test_terminal_return_control_keys
    snapshot = input("guest@test ~ % \n")
    guard = terminal_run(snapshot)
    assert_empty guard.checked("press ctrl+u").first.asks
    step = guard.checked("press ctrl+r").first
    assert_includes step.asks, "ctrl+r can run terminal input"
  end

  def vim_state(program = "nvim")
    typed = line(input("guest@test ~ % \n"), nil, "start #{program}").after("action" => "type", "text" => program)
    line(input("guest@test ~ % #{program}\n"), typed, "start #{program}").after("action" => "key", "key" => "Return")
  end

  def test_terminal_line_view_and_vim_editor_identity
    started_view = vim_state("view")
    assert_equal "view", started_view["editor"]
    vim = input("~\n~\n", "vim", "11", parent: "10")
    insert = line(vim, started_view).after("action" => "type", "text" => "i")
    assert line(input("~\n~\n-- INSERT --\n", "vim", "11", parent: "10"), insert).inserting?

    started_vim = vim_state("vim")
    view = input("~\n~\n", "view", "11", parent: "10")
    insert = line(view, started_vim).after("action" => "type", "text" => "i")
    assert line(input("~\n~\n-- INSERT --\n", "view", "11", parent: "10"), insert).inserting?
  end

  def test_terminal_line_editor_mode_keys_and_unknown_commands
    started = vim_state("vim")
    vim = input("~\n~\n", "vim", "11", parent: "10")
    insert = line(vim, started).after("action" => "type", "text" => "i")
    assert line(input("~\n~\n", "vim", "11", parent: "10"), insert).inserting?
    assert line(input("~\n~\n-- INSERT --\n", "vim", "11", parent: "10"), insert).inserting?
    refute line(input("~\n~\n-- NORMAL --\n", "vim", "11", parent: "10"), insert).inserting?

    escape = line(vim, started).after("action" => "key", "key" => "Escape")
    assert_equal "", escape["typed"]
    refute escape["dirty"]
    down = line(vim, started).after("action" => "key", "key" => "Down")
    assert_equal "", down["typed"]
    back = line(vim, started).after("action" => "key", "key" => "BackSpace")
    assert_equal true, back["dirty"]

    typed = line(vim, started).after("action" => "type", "text" => "x")
    assert_equal true, typed["dirty"]

    ex = line(vim, started).after("action" => "type", "text" => ":normal dd")
    problem = line(input("", "vim", "11", parent: "10"), ex).return_problem
    assert_equal "it runs an editor command", problem[:reason]
    assert_equal ":normal dd", problem[:line]
  end

  def test_terminal_line_editor_submit_paste_and_insert
    started = vim_state("vim")
    vim = input("~\n~\n", "vim", "11", parent: "10")
    insert = line(vim, started).after("action" => "type", "text" => "i")
    submitting = line(input("~\n~\n-- INSERT --\n", "vim", "11", parent: "10"), insert)
    state = submitting.after("action" => "key", "key" => "Return")
    assert_equal true, state["insert"]
    assert_equal "", state["typed"]

    paste = line(vim, started).after("action" => "type", "text" => ":set paste")
    pasted = line(input("", "vim", "11", parent: "10"), paste).after("action" => "key", "key" => "Return")
    assert_equal true, pasted["paste"]
    nopaste = line(input("", "vim", "11", parent: "10"), pasted).after("action" => "type", "text" => ":set nopaste")
    unpasted = line(input("", "vim", "11", parent: "10"), nopaste).after("action" => "key", "key" => "Return")
    assert_equal false, unpasted["paste"]
    write = line(input("", "vim", "11", parent: "10"), started).after("action" => "type", "text" => ":w")
    saved = line(input("", "vim", "11", parent: "10"), write).after("action" => "key", "key" => "Return")
    assert_equal false, saved["paste"]
    assert_equal "", saved["typed"]

    nano_typed = line(input("guest@test ~ % \n"), nil, "start nano").after("action" => "type", "text" => "nano")
    nano_screen = input("guest@test ~ % nano\n")
    nano_started = line(nano_screen, nano_typed, "start nano").after("action" => "key", "key" => "Return")
    nano = input("", "nano", "11", parent: "10")
    assert line(nano, nano_started).inserting?
    nano_typed_text = line(nano, nano_started).after("action" => "type", "text" => "hello")
    assert_equal true, nano_typed_text["insert"]
    nano_return = line(nano, nano_typed_text).after("action" => "key", "key" => "Return")
    assert_equal true, nano_return["insert"]
  end

  def test_terminal_line_shell_submit_non_editor_and_dirty
    typed = line(input("guest@test ~ % \n"), nil, "run vim -c q").after("action" => "type", "text" => "vim -c q")
    risky = line(input("guest@test ~ % vim -c q\n"), typed, "run vim -c q").after("action" => "key", "key" => "Return")
    refute risky.key?("editor")
    assert_equal "", risky["typed"]

    dirty = line(input("guest@test ~ % vim\n"), typed).after("action" => "key", "key" => "BackSpace")
    submitted = line(input("guest@test ~ % vim\n"), dirty).after("action" => "key", "key" => "Return")
    refute submitted.key?("editor")
    assert_equal "", submitted["typed"]
    cleared = line(input("guest@test ~ % vim\n"), typed).after("action" => "key", "key" => "ctrl+u")
    assert_equal "", cleared["typed"]
    refute cleared["dirty"]
  end

  def test_terminal_return_in_other_apps_and_clear_shell
    safari = Wrangle::AgentGuard.new(front: "Safari", run: nil, asks: true)
    assert_includes safari.checked("press return").first.asks, "Return may send in Safari"
    textedit = Wrangle::AgentGuard.new(front: "TextEdit", run: nil, asks: true)
    assert_empty textedit.checked("press return").first.asks
    assert_empty textedit.checked("type hello").first.asks
    snapshot = input("guest@test ~ % \n")
    assert_empty terminal_run(snapshot).checked("press return").first.asks
    terminal = Wrangle::AgentGuard.new(front: "Terminal", run: nil, asks: true)
    assert_empty terminal.checked("click \"OK\"").first.asks
    opened = Wrangle::AgentGuard.new(front: "Safari", run: nil, asks: true)
    steps = opened.checked("open Terminal then type ls")
    assert_equal(%w[open type], steps.map { |step| step.step["action"] })
  end

  def test_terminal_line_mismatched_program_blank_line_and_named_unknown
    started = vim_state("vim")
    nano = input("", "nano", "11", parent: "10")
    assert_equal "the program there isn't known", line(nano, started).return_reason

    typed = line(input("guest@test ~ % \n"), nil, "run ls").after("action" => "type", "text" => "ls")
    screen = input("some output\n\nguest@test ~ % ls\n")
    assert_nil line(screen, typed, "run ls").return_reason

    blank = line(input("\n", "zsh"))
    assert_equal "the line can't be read", blank.return_reason

    no_prompt = line(input("ls\n"), typed, "run ls").return_problem
    assert no_prompt[:unknown]
    assert_equal "the line can't be read", no_prompt[:reason]

    missing = line(input("guest@test ~ % \n"), typed, "run ls", reader: -> { {} }).return_problem
    assert missing[:unknown]
    assert_equal "the text isn't on the screen", missing[:reason]

    tool_typed = line(input("guest@test ~ % \n"), nil, "run mytool").after("action" => "type", "text" => "mytool --x")
    assert_nil line(input("guest@test ~ % mytool --x\n"), tool_typed, "run mytool").return_reason

    busy = line(input("guest@test ~ % old\n"), nil).after("action" => "type", "text" => "ls")
    assert_equal true, busy["dirty"]
    assert_equal "ls", busy["typed"]

    typed = line(input("guest@test ~ % \n"), nil, "run ls").after("action" => "type", "text" => "ls")
    more = line(input("guest@test ~ % ls\n", "zsh", "11"), typed, "run ls").after("action" => "type", "text" => " -la")
    assert_equal true, more["dirty"]
    assert_equal "ls -la", more["typed"]
  end

  def with_vnc_binary(path)
    original = Wrangle::VncTool.method(:binary)
    Wrangle::VncTool.define_singleton_method(:binary) { |**| path }
    yield
  ensure
    Wrangle::VncTool.define_singleton_method(:binary, original)
  end
end
