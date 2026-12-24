# frozen_string_literal: true

require "open3"
require "fileutils"
require "uri"
require "json"
require "digest"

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
    # Generic buttons (OK, Yes, Continue, Confirm, Accept, Agree, Approve) are not here: the Mac tool reads the
    # dialog around one and asks only when that dialog says one of these.
    WORDS = ["delete", "remove", "erase", "empty", "trash", "discard", "reset", "don['’]t\\s+save", "send",
             "submit", "post", "reply", "publish", "repost", "retweet", "buy", "pay", "purchase", "order",
             'check\\s*out', "subscribe", "unsubscribe", "transfer", "install", "uninstall", "allow", "trust",
             "authorize", 'shut\\s+down', "restart", 'force\\s+quit', "merge", "deploy"].freeze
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

    # front: [name, bundle id, window title, focused role, focused identifier], or a name alone. spoken: what the
    # user said, for addresses and typing, with any correction said since (a file `wrangle agent` writes).
    # pins: the file of apps this run may act in, one
    # "name<TAB>bundle" a line; nil when not pinned. asks: someone is there to say yes, so a risky step is put to
    # them instead of refused; what is never allowed stays refused.
    def initialize(front: self.class.front, spoken: self.class.spoken, pins: ENV.fetch("WRANGLE_AGENT_PINS", nil),
                   browser: -> { self.class.browser }, asks: ENV["WRANGLE_AGENT_ASKS"] == "1")
      @front, @bundle, *@context = Array(front).map { _1.to_s.strip }
      @front = @front.to_s
      @spoken = spoken.to_s
      @pins = pins
      @browser = browser
      @asks = asks
    end

    def self.spoken
      said = ENV.fetch("WRANGLE_AGENT_SAID", nil)
      [ENV.fetch("WRANGLE_AGENT_REQUEST", nil), said && File.exist?(said) ? File.read(said) : nil].compact.join("\n")
    end

    # Only looking: the app in front, which must be one this run may act in.
    def look
      refuse("cannot identify the front app") if @front.empty?
      refuse("cannot photograph #{@front}") if store?(@front, @bundle)
      check_pinned
      ["this-mac", "--app", @front, "--require-front"]
    end

    STRICT = ["--refuse-text", "(?i)#{RISK}"].freeze

    # The whole batch in one call, as checked: with nobody to ask, anything risky is refused.
    def arguments(request = nil)
      return look unless request

      look + STRICT + ["--batch", JSON.generate(checked(request).map(&:step))]
    end

    Checked = Struct.new(:step, :asks, :app, :selected, keyword_init: true)

    # Each step from `from` on, with what about it needs the user's yes (empty when nothing), the app it acts in,
    # and whether Select All was in effect before it. Anything never allowed refuses the whole rest at once.
    def checked(request, from: 0, selected: nil)
      look
      steps = Instant.new(here: true).steps(request)
      refuse("no step #{from + 1}") unless from.between?(0, steps.size - 1)
      rest = steps.drop(from)
      result = check_all(rest, selected)
      pin(rest)
      remember_selection
      result
    rescue Instant::NotUnderstood => e
      refuse(e.message)
    end

    # What the user is asked, composed here from the checked step and never from the model's words. Nil when it is
    # too long to show whole, which refuses instead.
    def self.question(checked, reasons = checked.asks)
      detail = "#{visible(words(checked.step))}\nWhy ask: #{visible(shown(reasons).join("; "))}"
      return if detail.lines.size > 6 || detail.size > 400

      # An address has no app of its own: it goes to whichever browser is the default.
      app = checked.app == "browser" ? "your browser" : visible(checked.app)
      ["Let the agent do this in #{app}?", detail]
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

    def self.words(step)
      case step["action"]
      when "click"
        verb = { "right" => "Right-click" }.fetch(step["button"]) { step["count"].to_i > 1 ? "Double-click" : "Click" }
        "#{verb} “#{step["says"]}”"
      when "key" then "Press #{step["key"].split("+").map do |key|
        KEY_NAMES.fetch(key) do
          key.size == 1 ? key.upcase : key
        end
      end.join("-")}"
      when "type" then "Type exactly “#{step["text"].to_s.gsub(/\r\n|[\r\n]/, "⏎").gsub("\\n", "⏎")}”"
      when "open" then "Open #{step["app"] || step["url"]}"
      when "wheel" then "Scroll #{step["to"]}"
      when "select" then "Select #{selection(step)}"
      else step["action"].to_s
      end
    end

    def self.selection(step)
      return "#{step["unit"]} #{step["number"]}" if step["unit"] && !step["says"] && step["number"] != -1

      which = { nil => "", -1 => "last " }.fetch(step["number"]) { "##{step["number"]} " }
      return "#{which}from “#{step["says"]}” to “#{step["to"]}”" if step["to"]

      [which + step["unit"].to_s, ("“#{step["says"]}”" if step["says"])].reject { _1.to_s.empty? }.join(" ")
    end

    KEY_NAMES = { "super" => "Command", "ctrl" => "Control", "alt" => "Option", "shift" => "Shift", "space" => "Space",
                  "BackSpace" => "Delete", "Delete" => "Forward Delete" }.freeze

    # Binds a yes to this one step, here, now: a fresh nonce each question, the app in front, its window and what
    # has the keyboard, the step itself and the reasons asked about.
    def digest(checked, index, nonce, reasons = checked.asks)
      Digest::SHA256.hexdigest(JSON.generate([nonce, @front, @bundle.to_s, @context, checked.app, index, checked.step,
                                              reasons.uniq.sort]))
    end

    # Written when the run starts: the app in front when the user confirmed.
    def self.pin(path, name, bundle)
      File.write(path, "#{name}\t#{bundle}\n", mode: "a", perm: 0o600)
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

    def check_all(steps, selected)
      app = [@front, @bundle]
      @selected = selected.nil? ? kept_selection : selected
      steps.map do |step|
        app = [step.fetch("app", "browser"), ""] if step["action"] == "open"
        before = @selected
        @reasons = []
        check(step, *app)
        check_selection(step)
        Checked.new(step:, asks: @reasons, app: app.first, selected: before || false)
      end
    end

    # Select all, then Delete or typed text, replaces a whole document, and Notes saves it at once. Across calls too.
    # "text": only what a select step chose, which the user asked to cut or paste over when they asked for that.
    def check_selection(step)
      key = step["key"].to_s
      all = key.split("+").sort == %w[a super]
      if @selected && (step["action"] == "type" || replaces?(key))
        ask(@selected == "text" ? "this key or typing replaces the selected text" :
              "this key or typing after select all replaces everything")
      elsif @selected && @selected != "text" && %i[cut paste].include?(clipboard_verb(key))
        ask("cut or paste after select all replaces everything")
      end
      # This-mac may refuse a later key, so only a click or an open, never a key that may not have run, clears it.
      @selected = "all" if all
      @selected = false if %w[click open].include?(step["action"])
      @selected ||= "text" if step["action"] == "select"
    end

    MOVES = %w[Up Down Left Right Home End Page_Up Page_Down Escape].freeze

    # Whether a key may put something in the place of selected text, or delete it: Return, Tab, Space, Delete and
    # Control-D, -H, -K and the like. Moving does not, nor do Command shortcuts: cut and paste have a rule of their own.
    def replaces?(combo)
      *held, key = combo.split("+")
      return false if key.nil? || MOVES.include?(key) || key.match?(/\AF\d+\z/)
      return true if %w[Delete BackSpace].include?(key)
      return false if key == "Tab" && held.intersect?(%w[ctrl super])

      held.include?("ctrl") || !held.include?("super")
    end

    def clipboard_verb(combo)
      *held, key = combo.split("+")
      return unless held.include?("super") && !held.include?("ctrl")
      return :paste if key == "v"

      { "c" => :copy, "x" => :cut }[key] if held == ["super"]
    end

    # Only the user's own words unlock these; this-mac then checks the field and whether the clipboard is secret.
    def check_clipboard(combo)
      verb = clipboard_verb(combo) or return
      return if ClipboardWords.asked?(verb, @spoken)

      refuse("the user did not say to #{verb}; they can ask for it in their own words")
    end

    def kept_selection
      return unless @pins && File.exist?(selection_file)

      File.read(selection_file) == "text" ? "text" : "all"
    end

    def selection_file = "#{@pins}.selected"

    def remember_selection
      return unless @pins

      @selected ? File.write(selection_file, @selected.to_s, perm: 0o600) : FileUtils.rm_f(selection_file)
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
        ask("a newline may send in #{app}") if newline?(step["text"]) && !return_ok?(app, bundle)
        ask("you did not say this text") unless said?(step["text"])
      when "open" then check_open(step)
      when "wheel", "select" then nil
      else refuse("unknown action")
      end
    end

    def finder?(app, bundle) = listed?(FINDER, app, bundle)

    def check_key(combo, app, bundle)
      *held, key = combo.split("+")
      refuse("unsafe shortcut: #{combo}") if never_key?(combo)
      check_clipboard(combo)
      ask("#{combo} may quit or send") if unsafe_key?(combo)
      ask("Return may send in #{app}") if key == "Return" && !return_ok?(app, bundle)
      # What a letter does depends on the page, which the question cannot show: a yes would not be informed.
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
      refuse("no double click in Finder: it opens the file") if finder && step["count"].to_i > 1
      refuse("no right click: its menu runs commands nothing checks") if step["button"] == "right"
      ask("the label may send, delete or buy") if step["says"].match?(/#{RISK}/i)
      check_clipboard_label(step["says"].to_s)
      refuse("no Open in Finder: it opens the selected file") if finder && step["says"].to_s.match?(/\bopen\b/i)
    end

    # A Cut or Copy menu item or button is the key by another way. One that pastes asks, in this-mac.
    def check_clipboard_label(label)
      verb = label[/\A\W*(cut|copy)\b/i, 1] or return
      return if ClipboardWords.asked?(verb.downcase.to_sym, @spoken)

      refuse("the user did not say to #{verb.downcase}; they can ask for it in their own words")
    end

    def check_open(step)
      return refuse("cannot open #{step["app"]}") if step["app"] && (blocked?(step["app"]) || store?(step["app"]))
      return if step["app"]

      uri = URI.parse(step["url"])
      refuse("only http and https addresses") unless %w[http https].include?(uri.scheme&.downcase)
      refuse("an address with a user name") if uri.userinfo || step["url"].include?("@")
      ask("an address with ? or # can carry what is on screen away") if uri.query || uri.fragment ||
                                                                        step["url"].match?(/[?#]/)
      check_site(step["url"])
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
      named = SITES.select { |name, _| spoken_words.match?(/\b#{name}\b/) }.values.flatten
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
        (held.include?("super") && (%w[l t n d Delete BackSpace].include?(key) ||
                                    (key == "v" && held.include?("ctrl")) ||
                                    (key == "a" && held.include?("ctrl")) ||
                                    (key == "j" && held.intersect?(%w[shift alt]))))
    end

    # Asked: the question names the app it quits or the field it sends from, which the user can see.
    def unsafe_key?(combo)
      *held, key = combo.split("+")
      held.include?("super") && %w[q Return].include?(key)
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
