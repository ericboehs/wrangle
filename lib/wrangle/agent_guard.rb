# frozen_string_literal: true

require "open3"
require "fileutils"
require "uri"
require "json"
require "digest"
require_relative "agent_ai_apps"
require_relative "agent_clipboard"
require_relative "agent_search"
require_relative "agent_dialogs"
require_relative "agent_menus"
require_relative "terminal_line"
require_relative "agent_recovery"
require_relative "clipboard_words"
require_relative "scroll_phrase"
require_relative "secrets"
require_relative "agent_words"
require_relative "agent_guard_replay"

module Wrangle
  # Check the entire parsed batch before handing anything to the Mac. Only explicit opens change targets.
  # Apps match by name or by bundle identifier, which stays the same in every language.
  class AgentGuard # rubocop:disable Metrics/ClassLength
    include AgentClipboard
    include AgentSearch
    include AgentAiApps
    include AgentMenus
    include AgentRecovery
    include AgentTerminal
    extend AgentWords

    class Refused < Error; end

    STORES = ["1password", "1password 7", "passwords", "keychain access", "bitwarden", "keepassxc", "authy",
              "authy desktop", "dashlane", "enpass", "lastpass", "proton pass", "keeper password manager",
              "strongbox", "secrets", "com.1password.1password", "com.agilebits.onepassword7",
              "com.apple.passwords", "com.apple.keychainaccess", "com.bitwarden.desktop", "org.keepassxc.keepassxc",
              "com.authy.authy-mac", "com.dashlane.dashlanephonefinal", "in.sinew.enpass-desktop",
              "com.lastpass.lastpassmacdesktop", "me.proton.pass.electron", "com.keepersecurity.passwordmanager",
              "com.markmcguill.strongbox", "com.outercorner.secrets"].freeze
    EDITORS = (%w[code cursor zed xcode windsurf nova bbedit intellij pycharm webstorm rubymine goland clion
                  phpstorm rider datagrip fleet emacs macvim neovide] +
               ["visual studio code", "sublime text", "intellij idea", "intellij idea ce", "android studio",
                "com.apple.dt.xcode", "com.todesktop.230313mzl4w4u92", "dev.zed.zed", "com.panic.nova",
                "com.barebones.bbedit", "com.google.android.studio", "org.gnu.emacs", "org.vim.macvim",
                "com.exafunction.windsurf"]).freeze
    BLOCKED_OPEN = (STORES + %w[automator shortcuts securityagent usernotificationcenter coreservicesuiagent coreautha
                                raycast alfred launchbar] +
               ["system settings", "system preferences", "script editor", "activity monitor", "disk utility",
                "app store", "alfred 5", "jetbrains toolbox", "console", "directory utility", "migration assistant",
                "com.apple.automator", "com.apple.shortcuts", "com.apple.scripteditor2",
                "com.apple.systempreferences", "com.apple.activitymonitor", "com.apple.diskutility",
                "com.apple.appstore", "com.apple.securityagent", "com.apple.usernotificationcenter",
                "com.apple.coreservices.uiagent", "com.apple.localauthentication.uiagent",
                "com.apple.console", "com.raycast.macos", "com.runningwithcrayons.alfred", "at.obdev.launchbar",
                "hammerspoon", "keyboard maestro", "keyboard maestro engine", "bettertouchtool", "python launcher",
                "script debugger", "swift playgrounds", "screen sharing", "remote desktop",
                "microsoft remote desktop", "windows app", "termius", "utm", "docker", "docker desktop",
                "org.hammerspoon.hammerspoon", "com.hegenberg.bettertouchtool", "com.docker.docker",
                "org.python.pythonlauncher", "com.apple.playgroundsmac", "com.apple.screensharing",
                "com.apple.remotedesktop", "com.microsoft.rdc.macos", "com.termius-dmg.mac", "com.utmapp.utm"]).freeze
    BLOCKED = (BLOCKED_OPEN + EDITORS).freeze
    # Whole families, by the start of the bundle identifier. Keep the toolbox excluded even under an alias.
    BLOCKED_FAMILIES = %w[com.jetbrains. com.microsoft.vscode com.sublimetext.
                          com.stairways.keyboardmaestro com.latenightsw.scriptdebugger].freeze
    OPEN_BLOCK_PREFIXES = %w[com.stairways.keyboardmaestro com.latenightsw.scriptdebugger com.jetbrains.toolbox].freeze
    FINDER = ["finder", "com.apple.finder"].freeze
    # Keys that only move or close: every other key without Command or Control types a character, which a web app
    # such as Gmail or X takes as a shortcut (e archives, # deletes, t reposts).
    NAMED_KEYS = %w[Return Tab Escape space BackSpace Delete Up Down Left Right Home End Page_Up Page_Down].freeze
    BROWSERS = %w[com.apple.safari com.apple.safaritechnologypreview com.google.chrome org.chromium.chromium
                  org.mozilla.firefox com.microsoft.edgemac com.brave.browser company.thebrowser.browser
                  company.thebrowser.dia com.vivaldi.vivaldi com.operasoftware.opera com.kagi.kagimacos
                  app.zen-browser.zen].freeze
    # A site said by name alone. Any other must be said as name plus ending, such as "example.org".
    SITES = { "github" => ["github.com"], "gitlab" => ["gitlab.com"], "google" => ["google.com"], "x.com" => ["x.com"],
              "youtube" => ["youtube.com"], "wikipedia" => ["wikipedia.org"], "apple" => ["apple.com"],
              "amazon" => ["amazon.com"], "reddit" => ["reddit.com"], "bbc" => ["bbc.co.uk", "bbc.com"],
              "hacker news" => ["news.ycombinator.com"], "stack overflow" => ["stackoverflow.com"],
              "internet archive" => ["archive.org"], "openstreetmap" => ["openstreetmap.org"] }.freeze
    # Return and newlines are refused everywhere else: in a browser, a chat or a web app they send.
    RETURN_OK = ["textedit", "notes", "com.apple.textedit", "com.apple.notes"].freeze
    # Generic buttons (OK, Yes, Continue, Confirm, Accept, Agree, Approve) are not here: the Mac tool reads the
    # dialog around one and asks only when that dialog says one of these.
    WORDS = ["move[[:space:]]+to[[:space:]]+bin", "empty[[:space:]]+bin", "force[[:space:]-]+push",
             "revoke", "terminate", "donate", "wipe", "roll[[:space:]]+back", "clear[[:space:]]+(?:history|data)",
             "block[[:space:]]+(?:user|sender|contact|caller|this|and[[:space:]]+report)",
             "(?:book|reserve)[[:space:]]+now", "place[[:space:]]+bid", "start[[:space:]]+(?:free[[:space:]]+)?trial",
             "make[[:space:]]+(?:public|private)", "transfer[[:space:]]+ownership",
             "delete", "remove", "erase", "empty", "trash", "discard", "reset", "don['’]t\\s+save", "send",
             "submit", "post", "reply", "publish", "repost", "retweet", "buy", "pay", "purchase", "order",
             'check\\s*out', "subscribe", "unsubscribe", "transfer", "install", "uninstall", "allow", "trust",
             "authorize", 'shut\\s+down', "restart", 'force\\s+quit', "merge", "deploy",
             "(?:cancel|end|close|deactivate)[[:space:]]+(?:[^[:space:]]+[[:space:]]+){0,4}" \
             "(?:subscription|membership|account|trial|booking|reservation|appointment)s?",
             "cancel[[:space:]]+(?:[^[:space:]]+[[:space:]]+){0,4}plan"].freeze
    # Asked about in the label the agent clicks, but not looked for in the text there, where they are everyday words.
    LABELS = /\b(?:archive|clear|quit|disable|sign[\s-]*out|log[\s-]*out)\b/i
    # Also handed to the Mac tool, which checks the line of text a click really lands on.
    RISK = "\\b(?:#{WORDS.join("|")})\\b".freeze

    # Asked of the Mac tool itself, so it is the very app the tool later checks before every key: name, bundle.
    def self.front = describe("--front-name")
    def self.browser = describe("--browser-name")

    def self.describe(flag)
      text, status = Open3.capture2(VncTool.binary, "this-mac", flag)
      return unless status.success?

      name, bundle, *context = text.force_encoding(Encoding::UTF_8).scrub.lines.map(&:strip)
      [name.to_s, bundle.to_s, *context]
    rescue SystemCallError
      nil
    end

    # front: [name, bundle id, window title, focused role, focused identifier], or a name alone. run: the AgentRun with
    # the apps this run may act in and the selection it left; nil when not pinned. spoken: what the user said, for
    # addresses and typing, with any correction said since. asks: someone is there to say yes, so a risky step is
    # put to them instead of refused; what is never allowed stays refused.
    def initialize(front: self.class.front, run: AgentRun.received, spoken: run&.said,
                   browser: -> { self.class.browser }, asks: run&.asks, input: nil)
      @front, @bundle, *@context = Array(front).map { _1.to_s.strip }
      @front = @front.to_s
      @spoken = spoken.to_s
      @run = run
      @browser = browser
      @asks = asks
      @input = input
    end

    # Only looking: the app in front, which must be one this run may act in.
    def look
      refuse("cannot identify the front app") if @front.empty?
      refuse("cannot photograph #{@front}") if store?(@front, @bundle)
      check_pinned
      ["this-mac", "--app", @front, "--require-front", *AgentDialogs.owners]
    end

    STRICT = ["--refuse-text", "(?i)#{RISK}"].freeze

    # The whole batch in one call, as checked: with nobody to ask, anything risky is refused.
    def arguments(request = nil)
      return look unless request

      checked(request).then { |steps| look + strict(*steps) + ["--batch", JSON.generate(steps.map(&:step))] }
    end

    Checked = Struct.new(:step, :asks, :app, :bundle, :selected, :clear_text, :terminal, :terminal_problem,
                         :recovery, keyword_init: true)

    # "Skip forward 45 seconds" means a video: the Mac tool refuses it unless a watch page is in front.
    WATCH = -> { true }

    # Each step from `from` on, with what about it needs the user's yes (empty when nothing), the app it acts in,
    # and whether Select All was in effect before it. Anything never allowed refuses the whole rest at once.
    def checked(request, from: 0, selected: nil)
      look
      steps = Instant.new(here: true, front: from.zero? ? @front : nil, watch: WATCH).steps(request)
      refuse("no step #{from + 1}") unless from.between?(0, steps.size - 1)
      rest = steps.drop(from)
      result = check_all(rest, selected)
      pin(rest)
      remember_selection
      result
    rescue Instant::Describes => e # Wording, not a limit: the agent may put it another way.
      raise Refused, "Nothing was done: #{e.message}"
    rescue Instant::Never => e
      refuse(e.message)
    rescue Instant::NotUnderstood => e
      raise Refused, "Nothing was done: #{e.message}. Say it as one of the " \
                     "plain requests you were given, such as open github.com or click \"Settings\"."
    end

    # Whether it is a plain click with nothing to ask about, on a name that the user's own words hold whole.
    def said_click?(checked)
      step = checked.step
      step["action"] == "click" && (step.keys - %w[action says wait]).empty? && checked.asks.empty? &&
        !squash(step["says"]).empty? && (@run&.replay? || said?(step["says"]))
    end

    # What the user is asked, composed here from the checked step and never from the model's words. Nil when it is
    # too long to show whole, which refuses instead.
    def self.question(checked, reasons = checked.asks)
      app = checked.app == "browser" ? "your browser" : visible(checked.app)
      if (problem = checked.terminal_problem)
        return terminal_question(problem, app)
      end

      detail = "#{visible(words(checked.step))}\nWhy ask: #{visible(shown(reasons).join("; "))}"
      return if detail.lines.size > 6 || detail.size > 400

      # An address has no app of its own: it goes to whichever browser is the default.
      ["Let the agent do this in #{app}?", detail]
    end

    def self.terminal_question(problem, app)
      if problem[:unknown] || problem[:line].nil?
        question = "Run a line that can't be read in #{app}?"
        detail = ["Typed: #{visible(problem[:typed])}", "On screen: #{visible(problem[:visible])}",
                  "Why ask: #{visible(problem[:reason])}"].join("\n")
      else
        question = "Run \"#{visible(problem[:line])}\" in #{app}?"
        detail = "Why ask: #{visible(problem[:reason])}"
      end
      return if detail.lines.size > 6 || detail.size > 400 || question.size > 400

      [question, detail]
    end

    # The reasons as the question says them: the text and the control under one click that read the same words
    # with the same tag are one control, said once. Only the wording merges; each reason is still waived alone.
    def self.shown(reasons)
      reasons = reasons.uniq
      reasons.filter_map do |reason|
        kind, rest = reason.match(/\Athe (text|control) there reads (.+)\z/m)&.captures
        next reason unless kind && reasons.include?("the #{kind == "text" ? "control" : "text"} there reads #{rest}")
        next if kind == "control"

        "the text and control there read #{rest}"
      end
    end

    # Control, format (bidi, zero width) and separator characters, shown instead of passed on: the question goes to
    # the HUD, the protocol and a terminal, none of which may be steered by them.
    def self.visible(text)
      text.to_s.gsub(/\r\n|[\r\n]/, "⏎").gsub("\t", "⇥").gsub(/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\p{Co}\p{Cn}]/) do |char|
        format("\\u{%X}", char.ord)
      end
    end

    # Binds a yes to this one step, here, now: a fresh nonce each question, the app in front, its window and what
    # has the keyboard, the step itself and the reasons asked about.
    def digest(checked, index, nonce, reasons = checked.asks)
      Digest::SHA256.hexdigest(JSON.generate([nonce, @front, @bundle.to_s, @context, checked.terminal&.token,
                                              checked.app, index, checked.step,
                                              reasons.uniq.sort]))
    end

    # The default "browser" may be an app that only hands addresses on to one. After an address was opened there, the
    # browser that came to the front is where this run goes on; any other app is not.
    def pin_browser
      return if @run.nil? || !BROWSERS.include?(normalize(@bundle)) || BROWSERS.include?(normalize(@browser.call&.last))

      @run.pin(@front, @bundle.to_s)
    end

    # Match whole words only, not a single character or a fragment of a longer name.
    def said?(text)
      typed = squash(text)
      return true if typed.empty?
      return false if typed.length < 2

      squash(@spoken).match?(/(?<![[:alnum:]])#{Regexp.escape(typed)}(?![[:alnum:]])/)
    end

    private

    def normalize(name) = name.to_s.downcase.delete_suffix(".app").squeeze(" ").strip

    # The Mac tool finds iTerm for "i term": such a spelling is on a list too. Only for lists that refuse.
    def listed?(list, name, bundle = nil)
      list.any? { collapse(_1) == collapse(name) } || (!bundle.to_s.empty? && list.include?(normalize(bundle)))
    end

    def collapse(name) = normalize(name).gsub(/[[:space:]\p{Pd}]+/, "")

    def store?(name, bundle = nil) = listed?(STORES, name, bundle)

    def blocked?(name, bundle = nil)
      listed?(BLOCKED, name, bundle) || BLOCKED_FAMILIES.any? { normalize(bundle).start_with?(_1) && !bundle.empty? }
    end

    def check_pinned
      return if @run.nil? || @run.pins.any? { |name, bundle| same?(name, bundle) }

      refuse("#{@front} came to the front; this run only acts in #{@run.pins.map(&:first).uniq.join(", ")}")
    end

    def same?(name, bundle)
      return normalize(bundle) == normalize(@bundle) unless bundle.to_s.empty? || @bundle.to_s.empty?

      normalize(name) == normalize(@front)
    end

    # The apps a checked batch opens may come to the front in later calls.
    def pin(steps)
      return unless @run

      steps.each do |step|
        next unless step["action"] == "open"

        name, bundle = step["app"] ? [step["app"], ""] : @browser.call
        refuse("cannot identify the default browser") if name.to_s.empty?
        @run.pin(name, bundle.to_s)
      end
    end

    def check_all(steps, selected)
      app = [@front, @bundle]
      @searches = @run&.searches.to_i
      start_selection(selected)
      steps.map do |step|
        app = [step.fetch("app", "browser"), ""] if step["action"] == "open"
        before = @selected
        @reasons = []
        @terminal_problem = nil
        @terminal = terminal_line(step, app)
        @recovery = recovery_for(step, app.last)
        check(step, *app)
        step["bracket"] = true if @terminal && step["action"] == "type" && @terminal.bracket_paste?(step["text"].to_s)
        check_selection(step, *app)
        Checked.new(step:, asks: @reasons, app: app.first, bundle: app.last, selected: before || false,
                    clear_text: @clear_text, terminal: @terminal, terminal_problem: @terminal_problem,
                    recovery: @recovery)
      end
    end

    def remember_selection
      return unless @run

      kind = @selected == "text" ? "text" : "all"
      @run.selected = (kind if @selected)
    end

    # The Mac tool also turns the two characters backslash-n into Return.
    def newline?(text) = text.match?(/\R|\\n/)

    def return_ok?(name, bundle)
      bundle.to_s.empty? ? RETURN_OK.include?(normalize(name)) : RETURN_OK.include?(normalize(bundle))
    end

    def check(step, app, bundle)
      refuse("cannot control #{app}") if blocked?(app, bundle)
      case step["action"]
      when "click", "choose" then check_target(step, app, bundle)
      when "key" then check_key(step["key"], app, bundle)
      when "type" then check_typing(step["text"], app, bundle)
      when "address" then refuse("only a direct voice command can do that: say ‘type WORDS in the address bar’")
      when "open" then check_open(step)
      # Playback only acts on a verified YouTube player or running music app, without changing the front app.
      when "wheel", "select", "place", "play", "pause", "seek", "mute", "unmute", "volume" then nil
      else refuse("unknown action")
      end
    end

    def finder?(app, bundle) = listed?(FINDER, app, bundle)

    def check_key(combo, app, bundle)
      *held, key = combo.split("+")
      refuse("unsafe shortcut: #{combo}") if forbidden_shortcut?(combo, app, bundle)
      check_clipboard(combo)
      ask("#{combo} may quit or send") if unsafe_key?(combo)
      check_return(combo, app, bundle)
      check_ai_key(key, app, bundle)
      ask("#{key} may pick in the menu a right click opened") if @run&.menu && %w[Return space].include?(key)
      # What a letter does depends on the page, which the question cannot show: a yes would not be informed.
      if !held.intersect?(%w[super ctrl]) && !NAMED_KEYS.include?(key) && !key.match?(/\AF\d+\z/)
        refuse("a letter, digit or sign key is a shortcut in many web apps; use type for text")
      end
      return unless finder?(app, bundle) && held.include?("super") && %w[o Down].include?(key)

      refuse("in Finder #{combo} opens the selected file")
    end

    def unsaid_secret?(text) = !said?(text) && sensitive?(text)

    def squash(text) = text.to_s.unicode_normalize(:nfkc).downcase.gsub(/[[:space:]]+|\\n/, " ").strip

    def check_click(step, finder)
      refuse("no double click in Finder: it opens the file") if finder && step["count"].to_i > 1
      ask("the label may send, delete or buy") if !@recovery && step["says"].match?(/#{RISK}/i)
      ask("the label may archive, clear, quit or sign out") if step["says"].match?(LABELS)
      check_clipboard_label(step["says"].to_s)
      refuse("no Open in Finder: it opens the selected file") if finder && step["says"].to_s.match?(/\bopen\b/i)
    end

    def check_open(step)
      return refuse("cannot open #{step["app"]}") if step["app"] && (blocked?(step["app"]) || store?(step["app"]))

      url = step["url"] or return

      uri = URI.parse(url)
      refuse("only http and https addresses") unless %w[http https].include?(uri.scheme&.downcase)
      refuse("an address with a user name") if uri.userinfo || url.include?("@")
      return if allow_search?(url)

      ask("an address with ? or # can carry what is on screen away") if uri.query || uri.fragment || url.match?(/[?#]/)
      check_site(url)
    rescue URI::Error
      refuse("not an address")
    end

    def check_site(url)
      host, path = url.match(%r{\A\w+://([^/?#]+)([/?#].*)?\z}m)&.captures
      host = host.to_s.downcase
      ask("you did not name #{host}") unless spoken_host?(host)
      ask("you did not say the path #{path}") unless spoken_path?(host, path.to_s)
    end

    # Addresses as said: "example dot org" is example.org.
    def spoken_words = @spoken.downcase.gsub(/\s+dot\s+/, ".")

    # Whole addresses in the request, such as "example.org", "localhost:3000" or "github.com/rails/rails".
    def spoken_addresses
      spoken_words.scan(%r{[a-z0-9-]+(?:\.[a-z0-9-]+)*(?::\d+)?(?:/[^\s,;"”]*)?}).map { _1.delete_suffix(".") }
    end

    # The site as said, with its ending, or a name from SITES. "www." adds nothing; any other part in front of the
    # site, or another ending, must be said too.
    def spoken_host?(host)
      return false if host.empty?

      said = spoken_addresses.map { _1.split("/", 2).first }
      # Dotted entries must match a whole spoken address, never part of another host.
      named = SITES.select { |n, _| !n.include?(".") && spoken_words.match?(/\b#{Regexp.escape(n)}\b/) }.values.flatten
      [host, host.delete_prefix("www.")].any? { said.include?(_1) || named.include?(_1) }
    end

    # A path is free for page scripts to read: only one said whole, after the site, may go.
    def spoken_path?(host, path)
      return true if path.empty? || path == "/"

      [host, host.delete_prefix("www.")].any? { spoken_addresses.include?("#{_1}#{path.downcase}") }
    end

    # Option-Space opens launchers such as Alfred and Raycast; Control-Fn reaches the menu bar and the Dock.
    # Never asked either, because the question cannot show what a yes would do: l and t (and n, a new window) put
    # the keyboard in the address bar; d is Don't Save in whatever dialog is up
    # (or a bookmark, or a duplicate); Command-Delete deletes whatever is selected; in Mail Control-Command-A
    # archives and Command-Shift-J or Command-Option-J deal with junk, again on whatever is selected.
    def never_key?(combo)
      *held, key = combo.split("+")
      (key == "space" && (held.include?("alt") || held.include?("super"))) ||
        (key.match?(/\AF\d+\z/) && held.include?("ctrl")) ||
        (key == "Escape" && held.include?("super") && held.include?("alt")) ||
        never_with_command?(held, key)
    end

    def never_with_command?(held, key)
      return false unless held.include?("super")

      %w[l t n d Delete BackSpace].include?(key) || (%w[v a].include?(key) && held.include?("ctrl")) ||
        (key == "j" && held.intersect?(%w[shift alt]))
    end

    # Asked: the question names the app it quits or the field it sends from, which the user can see. In a terminal, also
    # one inside a page, Control with m, j or o is Return.
    def unsafe_key?(combo)
      *held, key = combo.split("+")
      (held.include?("super") && %w[q Return].include?(key)) || (held == ["ctrl"] && %w[m j o].include?(key))
    end

    # With someone to ask, the step waits for their yes; with nobody, it is refused as before.
    def ask(reason)
      @asks ? @reasons << reason : refuse(reason)
    end

    def refuse(reason)
      raise Refused, "Blocked: #{reason}. Do not try to get around this. Tell the user what to do by hand."
    end
  end
end

Wrangle::AgentGuard.prepend(Wrangle::AgentGuardReplay)
Wrangle::AgentGuard.singleton_class.prepend(Wrangle::AgentGuardReplayClass)
