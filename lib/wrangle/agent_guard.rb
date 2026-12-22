# frozen_string_literal: true

require "open3"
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
                "com.exafunction.windsurf"]).freeze
    # Whole families, by the start of the bundle identifier.
    BLOCKED_FAMILIES = %w[com.jetbrains. com.microsoft.vscode com.sublimetext. com.apple.terminal].freeze
    # Return and newlines are refused everywhere else: in a browser, a chat or a web app they send.
    RETURN_OK = ["textedit", "notes", "com.apple.textedit", "com.apple.notes"].freeze
    WORDS = ["delete", "send", "buy", "pay", "purchase", "remove", "erase", "empty", "submit", "post", 'sign\\s+out',
             'log\\s*out', 'shut\\s+down', "restart", "confirm", "order", 'check\\s*out', "subscribe", "unsubscribe",
             "transfer", "install", "uninstall", "allow", "trust", "agree", "authorize", "discard", "trash", "reset",
             "don['’]t\\s+save", "publish", "merge", "approve", "accept", "share", "deploy", 'force\\s+quit', "ok",
             "yes", "continue", "clear", "archive", "leave", "replace"].freeze
    # Also handed to the Mac tool, which checks the line of text a click really lands on.
    RISK = "\\b(?:#{WORDS.join("|")})\\b".freeze
    # Labels a domain can sit under, so that "bbc.co.uk" is named by "bbc".
    SUFFIXES = %w[co com org net gov edu ac].freeze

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
      steps.each do |step|
        app = [step.fetch("app", "browser"), ""] if step["action"] == "open"
        check(step, *app)
      end
    end

    # The Mac tool also turns the two characters backslash-n into Return.
    def newline?(text) = text.match?(/\R|\\n/)

    def return_ok?(name, bundle)
      bundle.to_s.empty? ? RETURN_OK.include?(normalize(name)) : RETURN_OK.include?(normalize(bundle))
    end

    def check(step, app, bundle)
      refuse("cannot control #{app}") if blocked?(app, bundle)
      case step["action"]
      when "click" then check_click(step)
      when "key"
        refuse("unsafe shortcut: #{step["key"]}") if unsafe_key?(step["key"])
        refuse("Return may send in #{app}") if step["key"].end_with?("Return") && !return_ok?(app, bundle)
      when "type"
        refuse("a newline may send in #{app}") if newline?(step["text"]) && !return_ok?(app, bundle)
      when "open" then check_open(step)
      when "wheel" then nil
      else refuse("unknown action")
      end
    end

    def check_click(step)
      refuse("no right click: its menu runs commands nothing checks") if step["button"] == "right"
      refuse("unsafe click: #{step["says"]}") if step["says"].match?(/#{RISK}/i)
    end

    def check_open(step)
      return refuse("cannot open #{step["app"]}") if step["app"] && (blocked?(step["app"]) || store?(step["app"]))
      return if step["app"]

      uri = URI.parse(step["url"])
      refuse("an address with ? or # can carry what is on screen away") if uri.query || uri.fragment ||
                                                                           step["url"].match?(/[?#]/)
      refuse("an address with a user name") if uri.userinfo || step["url"].include?("@")
      authority = step["url"][%r{\A\w+://([^/]+)}, 1].to_s.downcase
      refuse("the user did not name #{authority}") unless spoken?(authority)
    rescue URI::Error
      refuse("not an address")
    end

    # "github" in the request names github.com; an IP address or localhost must be said whole.
    def spoken?(host)
      said = @spoken.downcase
      return true if !host.empty? && said.match?(/(?<![\w.-])#{Regexp.escape(host)}(?![\w-])/)

      labels = host.split(".")
      return false if labels.length < 2 || host.match?(/\A[\d.]+\z|:/)

      name = labels[-2]
      name = labels[-3] if labels.length > 2 && SUFFIXES.include?(name) && labels[-1].length == 2
      name.length > 1 && said.match?(/\b#{Regexp.escape(name)}\b/)
    end

    def unsafe_key?(combo)
      *held, key = combo.split("+")
      # Option-Space opens launchers such as Alfred and Raycast; Control-Fn reaches the menu bar and the Dock.
      return true if key == "space" && (held.include?("alt") || held.include?("super"))
      return true if key.match?(/\AF\d+\z/) && held.include?("ctrl")
      return true if key == "Escape" && held.include?("super") && held.include?("alt")
      return false unless held.include?("super")

      %w[q Delete BackSpace Return].include?(key) || (key == "d" && held.include?("shift"))
    end

    def refuse(reason)
      raise Refused, "Blocked: #{reason}. Do not try to get around this. Tell the user what to do by hand."
    end
  end
end
