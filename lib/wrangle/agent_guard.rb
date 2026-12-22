# frozen_string_literal: true

require "open3"

module Wrangle
  # Check the entire parsed batch before handing anything to the Mac. Only explicit opens change targets.
  class AgentGuard
    class Refused < Error; end

    STORES = ["1password", "1password 7", "passwords", "keychain access"].freeze
    # A terminal or an editor with one runs whatever is typed; the rest can change the Mac or spend money.
    BLOCKED = (STORES + %w[terminal iterm iterm2 ghostty kitty alacritty wezterm warp rex automator shortcuts code
                           cursor zed xcode securityagent usernotificationcenter] +
               ["system settings", "system preferences", "script editor", "visual studio code", "activity monitor",
                "disk utility", "app store"]).freeze
    CHAT = ["messages", "mail", "slack", "microsoft teams", "microsoft outlook", "discord", "whatsapp",
            "telegram", "signal", "teams", "outlook"].freeze
    # "browser" stands for whichever one an opened address lands in.
    BROWSERS = ["browser", "safari", "google chrome", "chromium", "firefox", "arc", "brave browser",
                "microsoft edge", "orion", "vivaldi", "opera", "dia"].freeze
    WORDS = ["delete", "send", "buy", "pay", "purchase", "remove", "erase", "empty", "submit", "post", 'sign\\s+out',
             'log\\s+out', 'shut\\s+down', "restart", "confirm", "order", "checkout", "subscribe", "unsubscribe",
             "transfer", "install", "uninstall", "allow", "trust", "agree", "authorize", "discard", "trash", "reset",
             "don['’]t\\s+save", "publish", "merge", "approve", "accept", "share", "deploy", 'force\\s+quit'].freeze
    # Also handed to the Mac tool, which checks the line of text a click really lands on.
    RISK = "\\b(?:#{WORDS.join("|")})\\b".freeze

    # Asked of the Mac tool itself, so it is the very name the tool later checks before every key.
    # Asked of the Mac tool itself, so it is the very name the tool later checks before every key.
    def self.front
      name, status = Open3.capture2(VncTool.binary, "this-mac", "--front-name")
      name.force_encoding(Encoding::UTF_8).scrub.strip if status.success?
    rescue SystemCallError
      nil
    end

    def initialize(front: self.class.front)
      @front = front.to_s.strip
    end

    def arguments(request = nil)
      refuse("cannot identify the front app") if @front.empty?
      refuse("cannot photograph #{@front}") if STORES.include?(normalize(@front))
      args = ["this-mac", "--app", @front, "--require-front"]
      return args unless request

      steps = Instant.new(here: true).steps(request)
      check_all(steps)
      args + ["--refuse-text", "(?i)#{RISK}", "--batch", JSON.generate(steps)]
    rescue Instant::NotUnderstood => e
      refuse(e.message)
    end

    private

    def normalize(name) = name.downcase.delete_suffix(".app").squeeze(" ").strip

    def check_all(steps)
      app = @front
      address = false # in a browser, is the keyboard still in the address bar?
      steps.each do |step|
        app = step.fetch("app", "browser") if step["action"] == "open"
        check(step, app)
        refuse("Return may send from a web page; open the address instead") if submits?(step, app) && !address
        address = step["action"] == "key" && step["key"] == "super+l" unless step["action"] == "type"
      end
    end

    def submits?(step, app)
      return false unless BROWSERS.include?(normalize(app))
      return step["key"].split("+").last == "Return" if step["action"] == "key"

      step["action"] == "type" && newline?(step["text"])
    end

    # The Mac tool also turns the two characters backslash-n into Return.
    def newline?(text) = text.match?(/\R|\\n/)

    def check(step, app)
      target = normalize(app)
      refuse("cannot control #{app}") if BLOCKED.include?(target)
      case step["action"]
      when "click"
        refuse("unsafe click: #{step["says"]}") if step["says"].match?(/#{RISK}/i)
      when "key"
        refuse("unsafe shortcut: #{step["key"]}") if unsafe_key?(step["key"])
        refuse("Return may send in #{app}") if CHAT.include?(target) && step["key"].split("+").last == "Return"
      when "type"
        refuse("a newline may send in #{app}") if CHAT.include?(target) && newline?(step["text"])
      when "wheel", "open" then nil
      else refuse("unknown action")
      end
    end

    def unsafe_key?(combo)
      *held, key = combo.split("+")
      return true if key == "space" && held.include?("ctrl") && held.include?("alt")
      return false unless held.include?("super")

      # Command-Space is Spotlight, which can start anything.
      %w[q Delete BackSpace Return space].include?(key) || (key == "d" && held.include?("shift"))
    end

    def refuse(reason)
      raise Refused, "Blocked: #{reason}. Do not try to get around this. Tell the user what to do by hand."
    end
  end
end
