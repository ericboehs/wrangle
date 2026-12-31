# frozen_string_literal: true

# rubocop:disable Metrics/ModuleLength
# rubocop:disable Metrics/AbcSize
# rubocop:disable Metrics/CyclomaticComplexity
# rubocop:disable Metrics/MethodLength
# rubocop:disable Metrics/PerceivedComplexity
# rubocop:disable Metrics/BlockNesting
# rubocop:disable Lint/DuplicateBranch
# rubocop:disable Style/NumberedParameters
# rubocop:disable Naming/MethodParameterName

module Wrangle
  # No shell evaluation. The line is split into words and operators here, and each program is judged on
  # its own: ordinary work runs, risky work asks, and anything unfamiliar runs only when the user named
  # the program in the request. Anything that cannot be read safely asks.
  module ShellLine
    EDITORS = %w[vim nvim nano view].freeze
    SHELLS = %w[zsh bash sh dash ksh fish].freeze
    CHATS = %w[claude codex pi gemini].freeze
    Verdict = Struct.new(:kind, :reason, :program, keyword_init: true)

    DELETE = %w[rm rmdir unlink].freeze
    OVERWRITE = %w[shred dd truncate].freeze
    DISK = %w[mkfs diskutil].freeze
    ADMIN = %w[sudo su doas].freeze
    KILL = %w[kill pkill killall].freeze
    POWER = %w[shutdown reboot halt poweroff].freeze
    PERMS = %w[chmod chown chflags].freeze
    NET = %w[ssh scp rsync sftp nc netcat telnet ftp].freeze
    SHELL_RUN = %w[eval source . exec].freeze
    SHELL_SET = %w[export unset readonly declare typeset local].freeze
    WRAPPERS = %w[command builtin nice nohup time timeout stdbuf watch parallel].freeze
    CLOUD = %w[docker podman kubectl terraform heroku aws gcloud az helm fly flyctl vercel netlify ansible
               ansible-playbook vagrant pulumi doctl eksctl minikube kind nix].freeze
    READ_SIMPLE = %w[ls cd pwd cat less head tail grep tree wc diff file stat du df cal echo printf which type man
                     history ps top htop uptime whoami mkdir touch].freeze
    READ_FLAGS = %w[list ls info search config doctor outdated deps uses environment dependency contents which
                    show freeze check help version test run run-script start].freeze
    WRITE_VERBS = %w[install uninstall remove rm upgrade update publish deploy release add ci reinstall i un init
                     x deprecate dist-tag version link unlink tap untap cleanup autoremove prune pack tag push
                     merge create delete close edit comment reopen ready review checkout clone fork gist].freeze
    RISKY_TARGETS = %w[install uninstall upgrade publish deploy release remove purge].freeze
    CLOUD_READ = %w[ps images image inspect logs version info list ls get describe show status output].freeze
    INTERPRETERS = %w[ruby python python3 node bash sh zsh dash ksh fish perl php lua].freeze
    EVAL_FLAGS = {
      "ruby" => %w[-e -E -r], "python" => %w[-c], "python3" => %w[-c], "node" => %w[-e -p --eval --print],
      "bash" => %w[-c], "sh" => %w[-c], "zsh" => %w[-c], "perl" => %w[-e -E], "dash" => %w[-c], "ksh" => %w[-c],
      "fish" => %w[-c -C --command --init-command], "php" => %w[-r], "lua" => %w[-e]
    }.freeze
    PACKAGE_MANAGERS = %w[brew gem npm yarn pnpm pip pip3 bundle cargo go swift apt apt-get yum dnf apk pacman].freeze
    PROJECT_TOOLS = %w[pytest rspec rubocop].freeze
    # A program given by its path is only what its name says in the folders the system and package managers fill.
    TRUSTED = %w[/bin /sbin /usr/bin /usr/sbin /usr/local/bin /opt/homebrew/bin].freeze
    READ_GH = %w[pr issue repo release run workflow auth status search browse gist].freeze
    READ_GH_VERBS = %w[list view status checks diff watch show].freeze

    LESS_RUNS = /\A(?:\+|-[a-zA-Z]*[oOkp]|--(?:log|lesskey|pattern))/i

    module_function

    def piped_into?(commands, idx) = idx.positive? && commands[idx - 1][:sep] == "|"

    # True only for the ordinary class, independent of what the user said.
    def ordinary?(line) = verdict(line).kind == :ordinary

    # Whether a line may be submitted without a question, given the user's own words.
    def run?(line, spoken: nil)
      v = verdict(line, spoken: spoken)
      v.kind == :ordinary || (v.kind == :unknown && named?(v.program, spoken))
    end

    # The plain reason to ask, or nil when the line runs.
    def reason(line, spoken: nil)
      v = verdict(line, spoken: spoken)
      return nil if v.kind == :ordinary || (v.kind == :unknown && named?(v.program, spoken))

      v.reason
    end

    def verdict(line, spoken: nil)
      parsed = parse(line.to_s)
      return parsed if parsed.is_a?(Verdict)

      commands = parsed
      results = commands.each_with_index.map do |cmd, idx|
        command_verdict(cmd[:words], commands, idx, cmd[:sep])
      end
      risky = results.find { _1.kind == :risky }
      return risky if risky

      unknown = results.find { _1.kind == :unknown }
      return Verdict.new(kind: :ordinary) unless unknown

      if unknown.program && named?(unknown.program, spoken)
        others = results.reject { _1.kind == :ordinary || (_1.kind == :unknown && named?(_1.program, spoken)) }
        return others.first if others.any?

        return Verdict.new(kind: :unknown, program: unknown.program)
      end
      Verdict.new(kind: :unknown, reason: unknown.reason, program: unknown.program)
    end

    def named?(program, spoken)
      return false if program.to_s.empty? || spoken.to_s.empty?

      name = program.downcase
      text = spoken.to_s.unicode_normalize(:nfkc).downcase
      text.match?(/(?<![[:alnum:]_])#{Regexp.escape(name)}(?![[:alnum:]_])/)
    end

    def parse(line)
      bad = hidden?(line)
      return Verdict.new(kind: :risky, reason: "it has hidden characters") if bad

      tokens = tokenize(line)
      return tokens if tokens.is_a?(Verdict)

      split_commands(tokens)
    end

    def hidden?(text)
      text.match?(/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/)
    end

    def read_var(line, i)
      rest = line[i..]
      if (m = rest.match(/\A\$(?:\{(HOME|PWD)\}|(HOME|PWD)(?![A-Za-z0-9_]))/))
        [m[0], m[0].length]
      end
    end

    def tokenize(line)
      tokens = []
      word = nil
      i = 0
      n = line.length
      flush = lambda do
        tokens << [:word, word] unless word.nil?
        word = nil
      end
      while i < n
        c = line[i]
        case c
        when " ", "\t"
          flush.call
          i += 1
        when "'"
          word ||= +""
          j = line.index("'", i + 1)
          return Verdict.new(kind: :risky, reason: "it has an unclosed quote") unless j

          seg = line[(i + 1)...j]
          return Verdict.new(kind: :risky, reason: "it has hidden characters") if hidden?(seg)

          word << seg
          i = j + 1
        when '"'
          word ||= +""
          i += 1
          closed = false
          while i < n
            ch = line[i]
            case ch
            when '"'
              closed = true
              i += 1
              break
            when "\\"
              return Verdict.new(kind: :risky, reason: "it escapes characters")
            when "`"
              return Verdict.new(kind: :risky, reason: "it runs a command from the screen")
            when "$"
              return Verdict.new(kind: :risky, reason: "it runs a command from the screen") if line[i + 1] == "("

              var = read_var(line, i)
              return Verdict.new(kind: :risky, reason: "it expands variables or runs a command") unless var

              word << var[0]
              i += var[1]
            else
              return Verdict.new(kind: :risky, reason: "it has hidden characters") if hidden?(ch)

              word << ch
              i += 1
            end
          end
          return Verdict.new(kind: :risky, reason: "it has an unclosed quote") unless closed
        when "\\"
          return Verdict.new(kind: :risky, reason: "it escapes characters")
        when "`"
          return Verdict.new(kind: :risky, reason: "it runs a command from the screen")
        when "$"
          word ||= +""
          return Verdict.new(kind: :risky, reason: "it runs a command from the screen") if line[i + 1] == "("

          var = read_var(line, i)
          return Verdict.new(kind: :risky, reason: "it expands variables or runs a command") unless var

          word << var[0]
          i += var[1]
        when "!"
          return Verdict.new(kind: :risky, reason: "it uses history expansion")
        when "#"
          return Verdict.new(kind: :risky, reason: "it has a comment or unreadable character")
        when ">", "<"
          flush.call
          two = line[i, 2]
          three = line[i, 3]
          op = if three == "<<<" then "<<<"
               elsif two == ">>" then ">>"
               elsif two == "<<" then "<<"
               elsif two == "<>" then "<>"
               else c
               end
          tokens << [:op, op]
          i += op.length
        when "|"
          flush.call
          if line[i, 2] == "||"
            tokens << [:op, "||"]
            i += 2
          elsif line[i, 2] == "|&"
            tokens << [:op, "|&"]
            i += 2
          else
            tokens << [:op, "|"]
            i += 1
          end
        when "&"
          flush.call
          if line[i, 2] == "&&"
            tokens << [:op, "&&"]
            i += 2
          elsif line[i, 2] == "&>"
            tokens << [:op, "&>"]
            i += 2
          else
            tokens << [:op, "&"]
            i += 1
          end
        when ";"
          flush.call
          if line[i, 2] == ";;"
            tokens << [:op, ";;"]
            i += 2
          else
            tokens << [:op, ";"]
            i += 1
          end
        when "(", ")"
          flush.call
          tokens << [:op, c]
          i += 1
        when "{", "}"
          word ||= +""
          word << c
          i += 1
        else
          return Verdict.new(kind: :risky, reason: "it has hidden characters") if hidden?(c)

          word ||= +""
          word << c
          i += 1
        end
      end
      flush.call
      tokens
    end

    def split_commands(tokens)
      commands = []
      words = []
      nil
      tokens.each do |type, value|
        if type == :word
          words << value
        else
          case value
          when ">", ">>", ">|", "&>", ">&"
            return Verdict.new(kind: :risky, reason: "it writes to a file")
          when "<", "<>"
            return Verdict.new(kind: :risky, reason: "it redirects input")
          when "<<", "<<<"
            return Verdict.new(kind: :risky, reason: "it uses a heredoc")
          when "&", ";;"
            return Verdict.new(kind: :risky, reason: "it uses shell syntax that can't be read safely")
          when "(", ")"
            return Verdict.new(kind: :risky, reason: "it groups commands")
          when "|&"
            return Verdict.new(kind: :risky, reason: "it pipes output and errors")
          when "|", "||", "&&", ";"
            return Verdict.new(kind: :risky, reason: "it has an empty command") if words.empty?

            commands << { words: words, sep: value }
            words = []
          end
        end
      end
      return Verdict.new(kind: :risky, reason: "it has an empty command") if words.empty?

      commands << { words: words, sep: nil }
      commands
    end

    def command_verdict(words, commands, idx, sep)
      assignment = false
      while words.first&.match?(/\A[A-Za-z_][A-Za-z0-9_]*=/)
        words = words.drop(1)
        assignment = true
      end
      return Verdict.new(kind: :risky, reason: "it sets variables before a command") if assignment && words.any?
      return Verdict.new(kind: :unknown, reason: "it sets variables", program: nil) if words.empty?

      name = words[0]
      args = words[1..]
      base = File.basename(name)
      return Verdict.new(kind: :risky, reason: "it runs a variable as a command") if name.include?("$")
      return Verdict.new(kind: :risky, reason: "it runs a file chosen by the shell") if name.match?(/[*?\[\]~]/)
      if base.match?(/[^\x20-\x7e]/)
        return Verdict.new(kind: :unknown, reason: "it runs a path that is not known",
                           program: base)
      end

      verdict = classify(base, args, commands, idx, sep)
      if name.include?("/") && verdict.kind == :ordinary && !TRUSTED.include?(File.dirname(name))
        return Verdict.new(kind: :unknown, reason: "it runs a program from an unusual folder", program: name)
      end

      verdict.program ||= base
      verdict
    end

    def classify(base, args, commands, idx, sep)
      return risky("it deletes files") if DELETE.include?(base)
      return risky("it overwrites files") if OVERWRITE.include?(base)
      return risky("it changes a disk") if DISK.include?(base) || base.start_with?("mkfs")
      return risky("it runs with administrator rights") if ADMIN.include?(base)
      return risky("it stops other programs") if KILL.include?(base)
      return risky("it shuts down the Mac") if POWER.include?(base)
      return risky("it controls system services") if base == "launchctl"
      return risky("it changes file permissions") if PERMS.include?(base)
      return risky("it connects to another computer") if NET.include?(base)
      return risky("it runs commands from the line or a file") if SHELL_RUN.include?(base)
      return risky("it changes shell settings") if SHELL_SET.include?(base)
      return risky("it runs another command") if WRAPPERS.include?(base)
      return risky("it changes scheduled tasks") if base == "crontab"
      return risky("it runs AppleScript") if base == "osascript"
      return risky("it runs commands from elsewhere") if base == "xargs"
      return risky("it changes command aliases") if %w[alias unalias].include?(base)
      return risky("it writes to a file") if base == "tee"
      return risky("it writes to a file") if base == "tree" && args.any? { _1.match?(/\A-[a-zA-Z]*o/) }
      return risky("it can run another program") if base == "man" && args.any? do
        _1.match?(/\A(?:-[PHCM]|--(?:pager|html|config))/)
      end
      return risky("it can run a command or write a file") if base == "less" && args.any? { _1.match?(LESS_RUNS) }
      # What comes through a pipe is their program, or can be: `echo "rm x" | sh`.
      return risky("it runs what comes through the pipe") if INTERPRETERS.include?(base) && piped_into?(commands, idx)

      case base
      when "mv", "cp" then clobber_verdict(args)
      when "find" then find_verdict(args)
      when "env" then env_verdict(args)
      when "defaults" then defaults_verdict(args)
      when "open" then open_verdict(args)
      when "curl", "wget" then download_verdict(base, args, commands, idx, sep)
      when "git" then git_verdict(args)
      when "gh", "glab" then gh_verdict(base, args)
      when *PACKAGE_MANAGERS then package_verdict(base, args)
      when "make", "rake", "just" then target_verdict(args)
      when *PROJECT_TOOLS then ordinary
      when *INTERPRETERS then interpreter_verdict(base, args)
      when *EDITORS then editor_verdict(args)
      when *CLOUD then cloud_verdict(args)
      when "sort" then sort_verdict(args)
      when "uniq" then uniq_verdict(args)
      when "rg" then rg_verdict(args)
      when "fd" then fd_verdict(args)
      when "file" then file_verdict(args)
      when "history" then history_verdict(args)
      when "date" then date_verdict(args)
      when *READ_SIMPLE then ordinary
      else unknown(base)
      end
    end

    def ordinary = Verdict.new(kind: :ordinary)
    def risky(reason) = Verdict.new(kind: :risky, reason: reason)
    def unknown(program) = Verdict.new(kind: :unknown, reason: "you did not name #{program}", program: program)

    def clobber_verdict(args)
      no_clobber = args.any? do |a|
        a == "--no-clobber" || (a.start_with?("-") && !a.start_with?("--") && a[1..].include?("n"))
      end
      no_clobber ? ordinary : risky("it overwrites files")
    end

    def find_verdict(args)
      bad = %w[-delete -exec -execdir -ok -okdir -fprint -fprint0 -fprintf -fls]
      return risky("it deletes files or runs commands") if args.any? { bad.include?(_1) }

      ordinary
    end

    def env_verdict(args)
      return risky("it sets variables before a command") if args.any? { _1.match?(/\A[A-Za-z_][A-Za-z0-9_]*=/) }

      if args.empty? || args.all? { _1.start_with?("-") }
        ordinary
      else
        risky("it sets variables before a command")
      end
    end

    def defaults_verdict(args)
      return risky("it changes system settings") if %w[write delete remove rename].include?(args[0])

      unknown("defaults")
    end

    def open_verdict(args)
      return risky("it opens a web address") if args.any? do
        _1.match?(%r{\A[a-z][a-z0-9+.-]*://}i) || _1.match?(/\Awww\./i)
      end

      unknown("open")
    end

    def download_verdict(base, args, _commands, _idx, sep)
      risky_flags = %w[-T --upload-file -d --data --data-binary --data-raw --data-urlencode -F --form --form-string
                       --post-file --post-data --post301 --post302 --post303 -X --request -o --output -O
                       --remote-name --output-document -J --remote-header-name --json --config -K]
      risky_flag = args.any? do |a|
        risky_flags.any? { |f| a == f || (f.start_with?("--") && a.start_with?("#{f}=")) } ||
          a.start_with?("-T", "-d", "-X", "-F")
      end
      return risky("it sends data or writes a file") if risky_flag
      return risky("it pipes a download into another program") if %w[| |&].include?(sep)

      unknown(base)
    end

    def git_verdict(args)
      rest = args.dup
      # -C DIR is a plain directory switch; -c and --exec-path can inject configuration or code.
      while rest.first == "-C"
        return unknown("git") unless rest[1]

        rest = rest.drop(2)
      end
      return risky("it changes git settings") if rest.intersect?(%w[-c --exec-path --config-env])
      return risky("it forces a change") if rest.any? { _1 == "--force" || _1.start_with?("--force-with-lease") }

      return risky("it can run another program") if rest.any? { _1.match?(/\A--(?:upload|receive)-pack|\Aext::/) }

      sub = rest[0]
      a = rest.drop(1)
      case sub
      when "status", "diff", "log", "show", "blame"
        return risky("it writes to a file") if a.any? { _1.match?(/\A(?:--output(?:=|\z)|-o|--ext-diff|--textconv)/) }

        ordinary
      when "branch"
        return risky("it changes branches") if a.any? do
          _1.match?(/\A-[dDmMcCf]/) || %w[--delete --move --copy --force --set-upstream-to].include?(_1)
        end
        return ordinary if a.empty? || a.all? { _1.start_with?("-") && !%w[-d -D -m -M -c -C -f].include?(_1) }

        risky("it changes branches")
      when "add", "commit", "fetch", "pull"
        ordinary
      when "switch"
        return risky("it forces a change") if a.intersect?(%w[-f --force --discard-changes])

        ordinary
      when "checkout"
        return ordinary if a.first == "-b" && a[1] && !a[1].start_with?("-") && a.drop(2).none? { _1.start_with?("-") }

        risky("it overwrites or switches files")
      when "stash"
        return risky("it deletes stashed work") if a.first && %w[drop clear pop apply].include?(a.first)

        ordinary
      when "remote"
        return ordinary if a.empty? || a.all? { %w[-v --verbose show].include?(_1) }

        risky("it changes git remotes")
      when "reset", "clean", "rebase", "push", "merge", "revert", "cherry-pick", "tag", "config", "submodule",
           "worktree", "gc", "prune", "filter-branch", "update-ref"
        risky(sub == "push" ? "it pushes to a remote" : "it changes git history or files")
      else
        unknown("git")
      end
    end

    def gh_verdict(base, args)
      return risky("it changes something on #{base}") if args.any? { WRITE_VERBS.include?(_1.downcase) }
      return risky("it sends a request to #{base}") if args.intersect?(%w[-X --method -f -F --field])
      return risky("it sends a request to #{base}") if args.first == "api"

      first = args.find { !_1.start_with?("-") }
      second = args.drop_while { _1.start_with?("-") }.drop(1).find { !_1.start_with?("-") }
      return ordinary if %w[status browse].include?(first)
      return ordinary if READ_GH.include?(first) && (second.nil? || READ_GH_VERBS.include?(second))

      unknown(base)
    end

    def package_verdict(base, args)
      if base == "bundle" && args[0] == "exec" && args[1]
        inner = args.drop(1)
        return command_verdict(inner, [], 0, nil)
      end
      return risky("it installs or changes software") if args.any? { WRITE_VERBS.include?(_1.downcase) }
      return risky("it installs or changes software") if %w[npm pnpm yarn].include?(base) && args.first == "exec"
      return risky("it installs or changes software") if %w[apt apt-get yum dnf apk pacman].include?(base) &&
                                                         args.any? do
                                                           %w[install remove upgrade update purge autoremove
                                                              clean].include?(_1.downcase)
                                                         end

      first = args.find { !_1.start_with?("-") }
      case base
      when "brew"
        return ordinary if first.nil? || %w[list ls info search config doctor outdated deps uses help].include?(first)
      when "gem"
        return ordinary if first.nil? || %w[list info search environment outdated dependency contents which
                                            help].include?(first)
      when "npm", "pnpm"
        return ordinary if first.nil? || %w[test run run-script ls list view info outdated audit help].include?(first)
        return ordinary if %w[start].include?(first)
      when "yarn"
        return ordinary if first.nil? || !WRITE_VERBS.include?(first.downcase)
      when "pip", "pip3"
        return ordinary if first.nil? || %w[list show freeze check help].include?(first)
      when "bundle"
        return ordinary if first.nil? || %w[exec list show check outdated help].include?(first)
      when "cargo"
        return ordinary if first.nil? || %w[test build run check bench doc help].include?(first)
      when "go"
        return ordinary if first.nil? || %w[test build run vet version env help].include?(first)
      when "swift"
        return ordinary if first.nil? || %w[test build run help].include?(first)
      when "apt", "apt-get", "yum", "dnf", "apk", "pacman"
        return ordinary if first.nil? || %w[list search show info policy help].include?(first)
      end
      unknown(base)
    end

    def target_verdict(args)
      return risky("it installs or changes software") if args.any? { RISKY_TARGETS.include?(_1.downcase) }

      ordinary
    end

    def interpreter_verdict(base, args)
      flags = EVAL_FLAGS.fetch(base, [])
      letters = flags.grep(/\A-\w\z/).map { _1[1] }.join
      # Letters can stand together: `bash -lc "rm x"`, `perl -ne`.
      together = /\A-\w*[#{letters}]/
      return risky("it runs code from the command line") if args.take_while { _1.start_with?("-") }.any? do |a|
        a.match?(together) || flags.any? { |f| a == f || a.start_with?("#{f}=") }
      end
      return risky("it runs code from the command line") if args.any? { flags.include?(_1) }
      return risky("it runs a module") if base.start_with?("python") && args.any? { _1.match?(/\A-\w*m/) }
      return ordinary if args.empty?
      return ordinary if args.intersect?(%w[--version -v -V --help -h])

      file = args.find { !_1.start_with?("-") }
      return risky("it runs code from the command line") if file.nil?

      ordinary
    end

    def editor_verdict(args)
      bad = %w[-c -S --cmd -u -s -w -W -i -E]
      return risky("it starts an editor with a command") if args.any? { _1.start_with?("+") || bad.include?(_1) }

      ordinary
    end

    def cloud_verdict(args)
      return ordinary if args.empty? || args.intersect?(%w[--version version help --help])

      words = args.reject { _1.start_with?("-") }.map(&:downcase)
      return risky("it changes containers or cloud resources") if words.any? do
        WRITE_VERBS.include?(_1) || %w[run exec apply destroy delete cp mv rm scale rollout].include?(_1)
      end
      return ordinary if words.any? { CLOUD_READ.include?(_1) }

      risky("it changes containers or cloud resources")
    end

    def sort_verdict(args)
      return risky("it writes to a file or runs a command") if args.any? do
        %w[-o --output --compress-program].include?(_1) || _1.start_with?("-o")
      end

      ordinary
    end

    def uniq_verdict(args)
      files = args.reject { _1.start_with?("-") }
      files.size > 1 ? risky("it writes to a file") : ordinary
    end

    def rg_verdict(args)
      return risky("it runs commands from elsewhere") if args.any? do
        _1 == "--pre" || _1.start_with?("--pre=") || _1 == "--hostname-bin"
      end

      ordinary
    end

    def fd_verdict(args)
      return risky("it runs commands from elsewhere") if args.any? do
        %w[-x --exec -X --exec-batch].include?(_1) || _1.start_with?("-x", "-X")
      end

      ordinary
    end

    def file_verdict(args)
      return risky("it compiles a magic file") if args.any? { %w[-C --compile].include?(_1) || _1.start_with?("-C") }

      ordinary
    end

    def history_verdict(args)
      return risky("it clears history") if args.any? { %w[-c -d].include?(_1) || _1.start_with?("-d") }

      ordinary
    end

    def date_verdict(args)
      return risky("it changes the clock") if args.any? { %w[-s --set].include?(_1) || _1.start_with?("--set=") }
      return risky("it changes the clock") if args.any? { !_1.start_with?("-", "+") }

      ordinary
    end
  end
end

# rubocop:enable Metrics/ModuleLength
# rubocop:enable Metrics/AbcSize
# rubocop:enable Metrics/CyclomaticComplexity
# rubocop:enable Metrics/MethodLength
# rubocop:enable Metrics/PerceivedComplexity
# rubocop:enable Metrics/BlockNesting
# rubocop:enable Lint/DuplicateBranch
# rubocop:enable Style/NumberedParameters
# rubocop:enable Naming/MethodParameterName
