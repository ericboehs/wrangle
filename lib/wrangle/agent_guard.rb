# frozen_string_literal: true

require "open3"

module Wrangle
  # Check the entire parsed batch before handing anything to the Mac. Only explicit opens change targets.
  class AgentGuard
    class Refused < Error; end

    STORES = ["1password", "1password 7", "passwords", "keychain access"].freeze
    BLOCKED = (STORES + %w[terminal iterm iterm2 ghostty kitty alacritty wezterm warp rex automator shortcuts] +
               ["system settings", "system preferences", "script editor"]).freeze
    CHAT = ["messages", "mail", "slack", "microsoft teams", "microsoft outlook", "discord", "whatsapp",
            "telegram", "signal", "teams", "outlook"].freeze
    RISK = /\b(?:delete|send|buy|pay|purchase|remove|erase|empty|submit|post|sign\s+out|log\s+out|shut\s+down|
             restart|confirm|order|checkout|subscribe|unsubscribe|transfer|install|allow|trust|agree|authorize|
             discard|trash|reset|don['’]t\s+save)\b/ix

    def self.front
      asn, status = Open3.capture2("/usr/bin/lsappinfo", "front")
      return unless status.success? && asn.strip.start_with?("ASN:")

      info, status = Open3.capture2("/usr/bin/lsappinfo", "info", "-only", "name", asn.strip)
      info.strip[/\A"?(?:LSDisplayName|name)"?\s*=\s*"([^"\n]+)"\z/i, 1] if status.success?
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
      app = @front
      steps.each do |step|
        app = step.fetch("app", "browser") if step["action"] == "open"
        check(step, app)
      end
      args + ["--batch", JSON.generate(steps)]
    rescue Instant::NotUnderstood => e
      refuse(e.message)
    end

    private

    def normalize(name) = name.downcase.delete_suffix(".app").squeeze(" ").strip

    def check(step, app)
      target = normalize(app)
      refuse("cannot control #{app}") if BLOCKED.include?(target)
      case step["action"]
      when "click"
        refuse("unsafe click: #{step["says"]}") if RISK.match?(step["says"])
      when "key"
        refuse("unsafe shortcut: #{step["key"]}") if unsafe_key?(step["key"])
        refuse("Return may send in #{app}") if CHAT.include?(target) && step["key"].split("+").last == "Return"
      when "type"
        # VNCInput also turns the two literal characters backslash-n into Return.
        refuse("a newline may send in #{app}") if CHAT.include?(target) && step["text"].match?(/\R|\\n/)
      when "wheel", "open" then nil
      else refuse("unknown action")
      end
    end

    def unsafe_key?(combo)
      *held, key = combo.split("+")
      return true if key == "space" && held.include?("ctrl") && held.include?("alt")
      return false unless held.include?("super")

      %w[q Delete BackSpace Return].include?(key) || (key == "d" && held.include?("shift"))
    end

    def refuse(reason)
      raise Refused, "Blocked: #{reason}. Do not try to get around this. Tell the user what to do by hand."
    end
  end
end
