# frozen_string_literal: true

require "open3"
require "fileutils"
require "uri"

module Wrangle
  # Check the entire parsed batch before handing anything to the Mac. Only explicit opens change targets.
  # Apps match by name or by bundle identifier, which stays the same in every language.
  class AgentGuard
    class Refused < Error; end

    STORES = ["1password", "1password 7", "passwords", "keychain access", "bitwarden", "keepassxc", "authy",
              "authy desktop", "dashlane", "enpass", "lastpass", "proton pass", "keeper password manager",
              "strongbox", "secrets", "com.1password.1password", "com.agilebits.onepassword7",
              "com.apple.passwords", "com.apple.keychainaccess", "com.bitwarden.desktop", "org.keepassxc.keepassxc",
              "com.authy.authy-mac", "com.dashlane.dashlanephonefinal", "in.sinew.enpass-desktop",
              "com.lastpass.lastpassmacdesktop", "me.proton.pass.electron", "com.keepersecurity.passwordmanager",
              "com.markmcguill.strongbox", "com.outercorner.secrets"].freeze
    # A terminal, an editor or a launcher runs whatever is typed; the rest can change the Mac or spend money.
    BLOCKED = (STORES + %w[terminal iterm iterm2 ghostty kitty alacritty wezterm warp rex automator shortcuts code
                           cursor zed xcode securityagent usernotificationcenter hyper tabby windsurf nova bbedit
                           raycast alfred launchbar intellij pycharm webstorm rubymine goland clion phpstorm rider
                           datagrip fleet emacs macvim neovide] +
               ["system settings", "system preferences", "script editor", "visual studio code", "activity monitor",
                "disk utility", "app store", "sublime text", "intellij idea", "intellij idea ce", "android studio",
                "alfred 5", "jetbrains toolbox", "console", "directory utility", "migration assistant",
                "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
                "org.alacritty", "com.github.wez.wezterm", "dev.warp.warp-stable", "co.zeit.hyper", "org.tabby",
                "com.apple.automator", "com.apple.shortcuts", "com.apple.scripteditor2", "com.apple.dt.xcode",
                "com.apple.systempreferences", "com.apple.activitymonitor", "com.apple.diskutility",
                "com.apple.appstore", "com.apple.securityagent", "com.apple.usernotificationcenter",
                "com.apple.console", "com.todesktop.230313mzl4w4u92", "dev.zed.zed", "com.panic.nova",
                "com.barebones.bbedit", "com.raycast.macos", "com.runningwithcrayons.alfred",
                "at.obdev.launchbar", "com.google.android.studio", "org.gnu.emacs", "org.vim.macvim",
                "com.exafunction.windsurf", "hammerspoon", "keyboard maestro", "keyboard maestro engine",
                "bettertouchtool", "python launcher", "script debugger", "swift playgrounds", "screen sharing",
                "remote desktop", "microsoft remote desktop", "windows app", "termius", "utm", "docker",
                "docker desktop", "claude", "chatgpt", "org.hammerspoon.hammerspoon", "com.hegenberg.bettertouchtool",
                "org.python.pythonlauncher", "com.apple.playgroundsmac", "com.apple.screensharing",
                "com.apple.remotedesktop", "com.microsoft.rdc.macos", "com.termius-dmg.mac", "com.utmapp.utm",
                "com.docker.docker", "com.anthropic.claudefordesktop", "com.openai.chat"]).freeze
    # Whole families, by the start of the bundle identifier.
    BLOCKED_FAMILIES = %w[com.jetbrains. com.microsoft.vscode com.sublimetext. com.apple.terminal
                          com.stairways.keyboardmaestro com.latenightsw.scriptdebugger].freeze
    FINDER = ["finder", "com.apple.finder"].freeze
    # Keys that only move or close: every other key without Command or Control types a character, which a web app
    # such as Gmail or X takes as a shortcut (e archives, # deletes, t reposts).
    NAMED_KEYS = %w[Return Tab Escape space BackSpace Delete Up Down Left Right Home End Page_Up Page_Down].freeze
    # A site said by name alone. Any other must be said as name plus ending, such as "example.org".
    SITES = { "github" => ["github.com"], "gitlab" => ["gitlab.com"], "google" => ["google.com"],
              "youtube" => ["youtube.com"], "wikipedia" => ["wikipedia.org"], "apple" => ["apple.com"],
              "amazon" => ["amazon.com"], "reddit" => ["reddit.com"], "bbc" => ["bbc.co.uk", "bbc.com"] }.freeze
    # Return and newlines are refused everywhere else: in a browser, a chat or a web app they send.
    RETURN_OK = ["textedit", "notes", "com.apple.textedit", "com.apple.notes"].freeze
    WORDS = ["delete", "send", "buy", "pay", "purchase", "remove", "erase", "empty", "submit", "post", 'sign\\s+out',
             'log\\s*out', 'shut\\s+down', "restart", "confirm", "order", 'check\\s*out', "subscribe", "unsubscribe",
             "transfer", "install", "uninstall", "allow", "trust", "agree", "authorize", "discard", "trash", "reset",
             "don['’]t\\s+save", "publish", "merge", "approve", "accept", "share", "deploy", 'force\\s+quit', "ok",
             "yes", "continue", "clear", "archive", "leave", "replace", "repost", "retweet", "comment", "reply",
             "commit", "push", "run", "execute", "follow", "like", "paste", "auto-?fill"].freeze
    # Also handed to the Mac tool, which checks the line of text a click really lands on.
    RISK = "\\b(?:#{WORDS.join("|")})\\b".freeze

    # Asked of the Mac tool itself, so it is the very app the tool later checks before every key: name, bundle.
    def self.front = describe("--front-name")
    def self.browser = describe("--browser-name")

    def self.describe(flag)
      text, status = Open3.capture2(VncTool.binary, "this-mac", flag)
      return unless status.success?

      name, bundle = text.force_encoding(Encoding::UTF_8).scrub.lines.map(&:strip)
      [name.to_s, bundle.to_s]
    rescue SystemCallError
      nil
    end

    # front: [name, bundle id], or a name alone. spoken: what the user said, for addresses. pins: the file of
    # apps this run may act in, one "name<TAB>bundle" a line; nil when not pinned.
    def initialize(front: self.class.front, spoken: ENV.fetch("WRANGLE_AGENT_REQUEST", nil),
                   pins: ENV.fetch("WRANGLE_AGENT_PINS", nil), browser: -> { self.class.browser })
      @front, @bundle = Array(front).map { _1.to_s.strip }
      @front = @front.to_s
      @spoken = spoken.to_s
      @pins = pins
      @browser = browser
    end

    def arguments(request = nil)
      refuse("cannot identify the front app") if @front.empty?
      refuse("cannot photograph #{@front}") if store?(@front, @bundle)
      check_pinned
      args = ["this-mac", "--app", @front, "--require-front"]
      return args unless request

      steps = Instant.new(here: true).steps(request)
      check_all(steps)
      pin(steps)
      remember_selection
      args + ["--refuse-text", "(?i)#{RISK}", "--batch", JSON.generate(steps)]
    rescue Instant::NotUnderstood => e
      refuse(e.message)
    end

    # Written when the run starts: the app in front when the user confirmed.
    def self.pin(path, name, bundle)
      File.write(path, "#{name}\t#{bundle}\n", mode: "a", perm: 0o600)
    end

    private

    def normalize(name) = name.to_s.downcase.delete_suffix(".app").squeeze(" ").strip

    def listed?(list, name, bundle = nil)
      list.include?(normalize(name)) || (!bundle.to_s.empty? && list.include?(normalize(bundle)))
    end

    def store?(name, bundle = nil) = listed?(STORES, name, bundle)

    def blocked?(name, bundle = nil)
      listed?(BLOCKED, name, bundle) || BLOCKED_FAMILIES.any? { normalize(bundle).start_with?(_1) && !bundle.empty? }
    end

    def check_pinned
      return unless @pins

      pinned = File.exist?(@pins) ? File.readlines(@pins, chomp: true).map { _1.split("\t", 2) } : []
      return if pinned.any? { |name, bundle| same?(name, bundle) }

      refuse("#{@front} came to the front; this run only acts in #{pinned.map(&:first).uniq.join(", ")}")
    end

    def same?(name, bundle)
      return normalize(bundle) == normalize(@bundle) unless bundle.to_s.empty? || @bundle.to_s.empty?

      normalize(name) == normalize(@front)
    end

    # The apps a checked batch opens may come to the front in later calls.
    def pin(steps)
      return unless @pins

      steps.each do |step|
        next unless step["action"] == "open"

        name, bundle = step["app"] ? [step["app"], ""] : @browser.call
        refuse("cannot identify the default browser") if name.to_s.empty?
        self.class.pin(@pins, name, bundle)
      end
    end

    def check_all(steps)
      app = [@front, @bundle]
      @selected = @pins && File.exist?(selection_file)
      steps.each do |step|
        app = [step.fetch("app", "browser"), ""] if step["action"] == "open"
        check(step, *app)
        check_selection(step)
      end
    end

    # Select all, then Delete or typed text, replaces a whole document, and Notes saves it at once. Across calls too.
    def check_selection(step)
      key = step["key"].to_s
      all = key.split("+").sort == %w[a super]
      if @selected && (step["action"] == "type" || key.match?(/(?:\A|\+)(?:Delete|BackSpace)\z/))
        refuse("Delete or typing after select all would replace everything")
      end
      # This-mac may refuse a later key, so only a click or an open, never a key that may not have run, clears it.
      @selected = all || (@selected && !%w[click open].include?(step["action"]))
    end

    def selection_file = "#{@pins}.selected"

    def remember_selection
      return unless @pins

      @selected ? File.write(selection_file, "", perm: 0o600) : FileUtils.rm_f(selection_file)
    end

    # The Mac tool also turns the two characters backslash-n into Return.
    def newline?(text) = text.match?(/\R|\\n/)

    def return_ok?(name, bundle)
      bundle.to_s.empty? ? RETURN_OK.include?(normalize(name)) : RETURN_OK.include?(normalize(bundle))
    end

    def check(step, app, bundle)
      refuse("cannot control #{app}") if blocked?(app, bundle)
      case step["action"]
      when "click" then check_click(step, finder?(app, bundle))
      when "key" then check_key(step["key"], app, bundle)
      when "type"
        refuse("a newline may send in #{app}") if newline?(step["text"]) && !return_ok?(app, bundle)
        refuse("type only text the user said") unless said?(step["text"])
      when "open" then check_open(step)
      when "wheel" then nil
      else refuse("unknown action")
      end
    end

    def finder?(app, bundle) = listed?(FINDER, app, bundle)

    def check_key(combo, app, bundle)
      *held, key = combo.split("+")
      refuse("unsafe shortcut: #{combo}") if unsafe_key?(combo)
      refuse("Return may send in #{app}") if key == "Return" && !return_ok?(app, bundle)
      if !held.intersect?(%w[super ctrl]) && !NAMED_KEYS.include?(key) && !key.match?(/\AF\d+\z/)
        refuse("a letter, digit or sign key is a shortcut in many web apps; use type for text")
      end
      return unless finder?(app, bundle) && held.include?("super") && %w[o Down].include?(key)

      refuse("in Finder #{combo} opens the selected file")
    end

    # Text the agent types must come from the request itself, never from the screen or the clipboard: whole words
    # only, and never one character, so text cannot be spelled out a letter at a time across steps or calls.
    def said?(text)
      typed = squash(text)
      return true if typed.empty?
      return false if typed.length < 2

      squash(@spoken).match?(/(?<![[:alnum:]])#{Regexp.escape(typed)}(?![[:alnum:]])/)
    end

    def squash(text) = text.to_s.unicode_normalize(:nfkc).downcase.gsub(/[[:space:]]+|\\n/, " ").strip

    def check_click(step, finder)
      refuse("no right click: its menu runs commands nothing checks") if step["button"] == "right"
      refuse("no double click in Finder: it opens the file") if finder && step["count"].to_i > 1
      refuse("unsafe click: #{step["says"]}") if step["says"].match?(/#{RISK}/i)
      refuse("no Open in Finder: it opens the selected file") if finder && step["says"].to_s.match?(/\bopen\b/i)
    end

    def check_open(step)
      return refuse("cannot open #{step["app"]}") if step["app"] && (blocked?(step["app"]) || store?(step["app"]))
      return if step["app"]

      uri = URI.parse(step["url"])
      refuse("an address with ? or # can carry what is on screen away") if uri.query || uri.fragment ||
                                                                           step["url"].match?(/[?#]/)
      refuse("an address with a user name") if uri.userinfo || step["url"].include?("@")
      check_site(step["url"])
    rescue URI::Error
      refuse("not an address")
    end

    def check_site(url)
      host, path = url.match(%r{\A\w+://([^/]+)(/.*)?\z}m)&.captures
      host = host.to_s.downcase
      refuse("the user did not name #{host}") unless spoken_host?(host)
      refuse("the user did not say the path #{path}") unless spoken_path?(host, path.to_s)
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
      named = SITES.select { |name, _| spoken_words.match?(/\b#{name}\b/) }.values.flatten
      [host, host.delete_prefix("www.")].any? { said.include?(_1) || named.include?(_1) }
    end

    # A path is free for page scripts to read: only one said whole, after the site, may go.
    def spoken_path?(host, path)
      return true if path.empty? || path == "/"

      [host, host.delete_prefix("www.")].any? { spoken_addresses.include?("#{_1}#{path.downcase}") }
    end

    def unsafe_key?(combo)
      *held, key = combo.split("+")
      # Option-Space opens launchers such as Alfred and Raycast; Control-Fn reaches the menu bar and the Dock.
      return true if key == "space" && (held.include?("alt") || held.include?("super"))
      return true if key.match?(/\AF\d+\z/) && held.include?("ctrl")
      return true if key == "Escape" && held.include?("super") && held.include?("alt")
      return false unless held.include?("super")

      # l and t (and n, a new window) put the keyboard in the address bar; v pastes what nobody said; d is
      # Don't Save; in Mail Control-Command-A archives and Command-Shift-J or Command-Option-J deal with junk.
      %w[q Delete BackSpace Return l t n v d].include?(key) || (key == "a" && held.include?("ctrl")) ||
        (key == "j" && held.intersect?(%w[shift alt]))
    end

    def refuse(reason)
      raise Refused, "Blocked: #{reason}. Do not try to get around this. Tell the user what to do by hand."
    end
  end
end
