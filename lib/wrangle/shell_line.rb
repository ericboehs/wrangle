# frozen_string_literal: true

require_relative "shell_options"

# rubocop:disable Metrics/ModuleLength
# rubocop:disable Metrics/AbcSize
# rubocop:disable Metrics/CyclomaticComplexity
# rubocop:disable Metrics/MethodLength
# rubocop:disable Metrics/PerceivedComplexity
# rubocop:disable Metrics/BlockNesting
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
    WRITE_VERBS = %w[install uninstall remove rm upgrade update publish deploy release add ci reinstall i un init
                     x deprecate dist-tag version link unlink tap untap cleanup autoremove prune pack tag push
                     merge create delete close edit comment reopen ready review checkout clone fork gist].freeze
    # Anywhere in the name of a target or script: "deploy:production", "db-reset".
    RISKY_TARGETS = %w[install uninstall upgrade publish deploy release remove purge clean clobber drop reset destroy
                       delete wipe push rollback].freeze
    # The variables a test runner is usually given. Others can name a shell or load code.
    TARGET_VARIABLES = %r{\A(?:TEST|SPEC|N|V|VERBOSE|DEBUG)=[\w./:-]*\z}
    CLOUD_READ = %w[ps images inspect logs version info list ls get describe show status output help].freeze
    CLOUD_THINGS = %w[image container volume network compose context s3 state workspace stack app apps].freeze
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
      verdict = check_options(base, args) || verdict unless verdict.kind == :risky
      if name.include?("/") && verdict.kind == :ordinary && !TRUSTED.include?(File.dirname(name))
        return Verdict.new(kind: :unknown, reason: "it runs a program from an unusual folder", program: name)
      end

      verdict.program ||= base
      verdict
    end

    # Git's depend on its command (git_verdict); those of an interpreter end where its script begins.
    def check_options(base, args)
      known = ShellOptions::KNOWN[base] or return
      args = args.take_while { _1.start_with?("-") } if INTERPRETERS.include?(base)
      odd_option(args, known) unless base == "bundle" && args.first == "exec"
    end

    def odd_option(args, known)
      odd = ShellOptions.odd(args, known)
      risky("Wrangle doesn't know what #{odd.split("=").first} does there") if odd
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
      return risky("it can run a command") if base == "less" && args.any? { _1.start_with?("+") }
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
      when *INTERPRETERS then interpreter_verdict(base, args)
      when *EDITORS then editor_verdict(args)
      when *CLOUD then cloud_verdict(args)
      when "uniq" then uniq_verdict(args)
      when "rg" then rg_verdict(args)
      when "fd" then fd_verdict(args)
      when "history" then history_verdict(args)
      when "date" then date_verdict(args)
      when *READ_SIMPLE, *PROJECT_TOOLS, "sort", "file" then ordinary
      else unknown(base)
      end
    end

    def ordinary = Verdict.new(kind: :ordinary)
    def risky(reason) = Verdict.new(kind: :risky, reason: reason)
    def unknown(program) = Verdict.new(kind: :unknown, reason: "you did not name #{program}", program: program)

    def clobber_verdict(args)
      kept = args.any? { |a| a == "--no-clobber" || a.match?(/\A-[a-zA-Z]*n/) }
      kept ? ordinary : risky("it overwrites files")
    end

    def find_verdict(args)
      bad = %w[-delete -exec -execdir -ok -okdir -fprint -fprint0 -fprintf -fls]
      return risky("it deletes files or runs commands") if args.any? { bad.include?(_1) }

      ordinary
    end

    def env_verdict(args)
      args.empty? || args == %w[-0] ? ordinary : risky("it sets variables or runs another command")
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
      return risky("it sends data or writes a file") if risky_flag || (base == "wget" && !args.include?("--spider"))
      return risky("it pipes a download into another program") if %w[| |&].include?(sep)

      unknown(base)
    end

    def git_verdict(args)
      rest = args.dup
      # -C DIR is a plain directory switch; -c and --exec-path can inject configuration or code.
      while rest.first == "-C"
        return risky("it is not complete") unless rest[1]

        rest = rest.drop(2)
      end
      # Only in front of the command; behind it, -c is an option of that command.
      return risky("it changes git settings") if rest.first&.match?(/\A(?:-c|--exec-path|--config-env)/)
      return risky("it forces a change") if rest.any? { _1 == "--force" || _1.start_with?("--force-with-lease") }

      return risky("it can run another program") if rest.any? { _1.match?(/\A--(?:upload|receive)-pack|\Aext::/) }

      sub, *a = rest
      return ordinary if sub.nil? || (a.empty? && ShellOptions::VERSION.include?(sub))
      return risky(GIT_WHY.fetch(sub, "it changes git history or files")) if GIT_ASKS.include?(sub)

      known = ShellOptions::GIT[sub]
      asked = git_command(sub, a) || (known && odd_option(a, known))
      return asked if asked

      known || sub == "checkout" ? ordinary : git_remote(sub, a)
    end

    GIT_ASKS = %w[reset clean rebase push merge revert cherry-pick tag config submodule worktree gc prune filter-branch
                  update-ref].freeze
    GIT_WHY = { "push" => "it pushes to a remote" }.freeze

    def git_command(sub, args)
      words = args.reject { _1.start_with?("-") }
      case sub
      when "branch" then risky("it changes branches") if words.any?
      when "checkout"
        new = args.first == "-b" && words.any? && args.drop(1) == words
        risky("it overwrites or switches files") unless new
      when "stash"
        risky("it changes stashed work") unless args.empty? || args.first.start_with?("-") ||
                                                %w[push save list show].include?(args.first)
      when "fetch", "pull"
        # A name such as origin main, not an address or a folder.
        risky("it takes code from another place") unless words.all? { _1.match?(%r{\A\w[\w./-]*\z}) }
      end
    end

    def git_remote(sub, args)
      return ordinary if sub == "remote" && args.all? { %w[-v --verbose show].include?(_1) }

      risky(sub == "remote" ? "it changes git remotes" : "Wrangle doesn't know what git #{sub} does")
    end

    def gh_verdict(base, args)
      return risky("it changes something on #{base}") if args.any? { WRITE_VERBS.include?(_1.downcase) }

      odd = odd_option(args, ShellOptions::KNOWN["gh"])
      return odd if odd

      first, second = args
      return ordinary if args.empty? || ShellOptions::VERSION.include?(first)
      return ordinary if %w[status browse search].include?(first)
      return ordinary if READ_GH.include?(first) && (second.nil? || READ_GH_VERBS.include?(second))

      risky("it may change something on #{base}")
    end

    # What each may do without a question; its first word has to be one of these.
    PACKAGE_READ = {
      "brew" => %w[list ls info search config doctor outdated deps uses help],
      "gem" => %w[list info search environment outdated dependency contents which help],
      "npm" => %w[test run run-script start ls list view info outdated audit help],
      "pnpm" => %w[test run run-script start ls list view info outdated audit help],
      "yarn" => %w[test run start build lint typecheck list info why outdated help],
      "pip" => %w[list show freeze check help], "pip3" => %w[list show freeze check help],
      "bundle" => %w[list show check outdated help],
      "cargo" => %w[test build run check bench doc help],
      "go" => %w[test build run vet version env help],
      "swift" => %w[test build run help]
    }.freeze
    SYSTEM_READ = %w[list search show info policy help].freeze

    def package_verdict(base, args)
      first = args.first
      return command_verdict(args.drop(1), [], 0, nil) if base == "bundle" && first == "exec" && args[1]
      return ordinary if args.any? && args.all? { ShellOptions::VERSION.include?(_1) || _1 == "-v" }
      # Alone, these two install what the project names.
      return risky("it installs or changes software") if args.empty? && %w[yarn bundle].include?(base)
      return ordinary if args.empty?
      return risky("it installs or changes software") if WRITE_VERBS.include?(first.downcase)
      return risky("it may install or change something") unless PACKAGE_READ.fetch(base, SYSTEM_READ).include?(first)

      package_arguments(base, first, args.drop(1))
    end

    def package_arguments(base, first, args)
      case base
      when "npm", "pnpm", "yarn"
        return risky("it installs or changes software") if first == "audit" && args.include?("fix")
        return risky("it installs, deletes or publishes something") if args.any? { risky_target?(_1) }
      when "go"
        return risky("it changes Go's settings") if first == "env" && args.any? { _1.start_with?("-") }
        return risky("it runs code from elsewhere") if args.any? { _1.include?("@") }
      end
      ordinary
    end

    def target_verdict(args)
      return risky("it installs, deletes or publishes something") if args.any? { risky_target?(_1) }
      return risky("it sets variables") if args.any? do
        !_1.start_with?("-") && _1.include?("=") && !_1.match?(TARGET_VARIABLES)
      end

      ordinary
    end

    def risky_target?(name) = !name.start_with?("-") && name.downcase.split(/[^a-z]+/).intersect?(RISKY_TARGETS)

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
      args.any? { _1.start_with?("+") } ? risky("it starts an editor with a command") : ordinary
    end

    # Only by the place of the words: "docker run alpine help" is no help, and "list" may be a name.
    def cloud_verdict(args)
      first, second = args
      return ordinary if args.empty? || (args.one? && ShellOptions::VERSION.include?(first))
      return risky("it can show secrets") if args.any? { _1.match?(/secret/i) }
      return ordinary if CLOUD_READ.include?(first)
      return ordinary if CLOUD_THINGS.include?(first) && CLOUD_READ.include?(second)

      risky("it changes containers or cloud resources")
    end

    def uniq_verdict(args)
      files = args.reject { _1.start_with?("-") }
      files.size > 1 ? risky("it writes to a file") : ordinary
    end

    def rg_verdict(args)
      runs = args.any? { _1.match?(/\A(?:--(?:pre|hostname-bin|search-zip)(?:=|\z)|-[a-zA-Z]*z)/) }
      runs ? risky("it can run another program") : ordinary
    end

    def fd_verdict(args)
      runs = args.any? { _1.match?(/\A(?:--exec|-[a-zA-Z]*[xX])/) }
      runs ? risky("it runs commands from elsewhere") : ordinary
    end

    def history_verdict(args)
      args.all? { _1.match?(/\A-?\d+\z/) } ? ordinary : risky("it can change the history")
    end

    def date_verdict(args)
      args.all? { _1.start_with?("-", "+") } ? ordinary : risky("it changes the clock")
    end
  end
end

# rubocop:enable Metrics/ModuleLength
# rubocop:enable Metrics/AbcSize
# rubocop:enable Metrics/CyclomaticComplexity
# rubocop:enable Metrics/MethodLength
# rubocop:enable Metrics/PerceivedComplexity
# rubocop:enable Metrics/BlockNesting
# rubocop:enable Style/NumberedParameters
# rubocop:enable Naming/MethodParameterName
