# frozen_string_literal: true

module Wrangle
  # Options that are known to do no harm, for each program whose others can write files, run code or change settings.
  # An option that is not here is a reason to ask: new versions bring new ones, and many can be shortened.
  module ShellOptions
    # name => [single letters, which may stand together, then whole options without their value]
    def self.list(letters, words = "") = [letters.chars, words.split].freeze

    VERSION = %w[--version --help].freeze
    PLAIN = list("")
    SHELL = list("xnuevf")
    EDITOR = list("ROopnMm", "--clean")
    RUNNER = list("sv", "--silent --if-present --workspaces --watch --coverage --verbose --json")
    KNOWN = {
      "tree" => list("adfilpsughDFLPIxCnNrtcvUJXqQA", "--dirsfirst --noreport --gitignore --prune --du --si"),
      "man" => list("kfaw"),
      "less" => list("NSRFXiIngMmqsueEr"),
      "sort" => list("bdfgiMhnRrVcCuzskt",
                     "--reverse --unique --numeric-sort --human-numeric-sort --version-sort --ignore-case " \
                     "--key --field-separator --check --stable --zero-terminated"),
      "file" => list("biILhkz", "--mime --mime-type --mime-encoding --brief"),
      "date" => list("uR", "--utc --universal -I -Iseconds -Iminutes -Ihours"),
      "cp" => list("nvRrpa", "--no-clobber --verbose --recursive --archive"),
      "mv" => list("nv", "--no-clobber --verbose"),
      "make" => list("jksnB", "--jobs --keep-going --silent --dry-run --always-make"),
      "rake" => list("jTPnmsv", "--jobs --tasks --dry-run --multitask --silent --verbose --trace"),
      "just" => list("lnqv", "--list --dry-run --quiet --verbose --summary"),
      "rubocop" => list("fPDFld", "--only --except --format --parallel --display-cop-names --fail-fast --lint"),
      "rspec" => list("feftbcdp", "--format --example --tag --backtrace --color --fail-fast --seed --order --profile " \
                                  "--dry-run"),
      "pytest" => list("qvxkmslraAfE", "--lf --ff --last-failed --failed-first --tb --maxfail --durations " \
                                       "--collect-only --verbose --quiet"),
      "vim" => EDITOR, "nvim" => EDITOR, "view" => EDITOR, "nano" => EDITOR,
      "sh" => SHELL, "bash" => SHELL, "zsh" => SHELL, "dash" => SHELL, "ksh" => SHELL, "fish" => PLAIN,
      "ruby" => list("wWvc"), "python" => list("uBvOq"), "python3" => list("uBvOq"), "perl" => list("wcTt"),
      "node" => list("vc", "--check --test --watch --trace-warnings"), "php" => list("lf"), "lua" => list("v"),
      "curl" => list("sSLIivfg", "--silent --show-error --location --head --include --verbose --fail --max-time " \
                                 "--compressed"),
      "gh" => list("RLsaAlSBHwq", "--repo --json --jq --template --web --limit --state --author --assignee --label " \
                                  "--search --base --head --comments --log --log-failed --job --exit-status " \
                                  "--required --interval --name-only --patch --color"),
      "npm" => RUNNER, "pnpm" => RUNNER, "yarn" => RUNNER,
      "pip" => list("ol", "--outdated --local --user --format"),
      "pip3" => list("ol", "--outdated --local --user --format"),
      "bundle" => list("", "--paths --strict --parseable --dry-run"),
      "cargo" => list("rpvqj", "--release --all --workspace --lib --bins --bin --example --test --doc --features " \
                               "--all-features --no-default-features --package --verbose --quiet --offline --locked " \
                               "--frozen --jobs --message-format --no-run --nocapture --ignored --test-threads"),
      "go" => list("vnx", "-race -run -count -short -cover -bench -timeout -json -failfast -parallel"),
      "swift" => list("cvj", "--configuration --filter --skip --verbose --parallel --jobs --product --target " \
                             "--enable-code-coverage"),
      "apt" => list("", "--installed --upgradable"), "apt-get" => PLAIN, "yum" => PLAIN, "dnf" => PLAIN,
      "apk" => PLAIN, "pacman" => PLAIN
    }.freeze

    GIT_READ = list("pszwbinaMCSGLcgqruUDRtvBFEPe",
                    "--short --porcelain --branch --stat --numstat --shortstat --name-only --name-status --oneline " \
                    "--graph --decorate --all --author --since --until --after --before --grep --follow --patch " \
                    "--no-patch --cached --staged --color --no-color --word-diff --color-words --ignore-all-space " \
                    "--ignore-space-change --ignore-blank-lines --max-count --skip --reverse --pretty --format " \
                    "--abbrev-commit --abbrev --date --merges --no-merges --first-parent --summary --diff-filter " \
                    "--find-renames --find-copies --unified --minimal --histogram --patience --long --ignored " \
                    "--untracked-files --show-stash --column --no-ext-diff --no-textconv --exit-code --quiet " \
                    "--check --compact-summary --branches --tags --remotes --simplify-by-decoration --left-right " \
                    "--topo-order --date-order")
    GIT = {
      "status" => GIT_READ, "diff" => GIT_READ, "log" => GIT_READ, "show" => GIT_READ, "blame" => GIT_READ,
      "branch" => list("avrliq", "--all --list --remotes --verbose --sort --contains --no-contains --merged " \
                                 "--no-merged --points-at --show-current --format --column --no-column --color " \
                                 "--no-color --abbrev --no-abbrev --ignore-case"),
      "add" => list("AuvnNpi", "--all --update --verbose --dry-run --patch --intent-to-add"),
      "commit" => list("amqvsS", "--all --message --quiet --verbose --signoff --gpg-sign"),
      "fetch" => list("vqapt", "--all --prune --tags --no-tags --quiet --verbose --dry-run --depth --unshallow"),
      "pull" => list("vqr", "--rebase --no-rebase --ff-only --ff --no-ff --autostash --quiet --verbose --tags"),
      "switch" => list("cqtd", "--create --quiet --track --detach --guess --no-guess"),
      "stash" => list("umpkq", "--message --include-untracked --keep-index --patch --quiet --stat --staged")
    }.freeze

    # The first option that is not known to be harmless, or nil.
    def self.odd(args, known)
      letters, words = known
      args.find do |arg|
        next if !arg.start_with?("-") || %w[- --].include?(arg)

        name = arg.split("=", 2).first
        !words.include?(name) && !VERSION.include?(arg) && !letters?(arg, letters)
      end
    end

    # Letters may stand together and carry a number or a separator: -la, -20, -j4, -U3, -t:
    def self.letters?(arg, letters)
      arg.match?(/\A-[a-zA-Z]*(?:\d*|[:,])\z/) && arg.scan(/[a-zA-Z]/).all? { letters.include?(_1) }
    end
  end
end
