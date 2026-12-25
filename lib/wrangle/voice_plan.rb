# frozen_string_literal: true

require "json"
require_relative "scroll_phrase"

module Wrangle
  # A plain request's steps, as the voice panel shows them before they happen, and whether it asks first. The same
  # rules as Plan in the Mac app's Voice.swift (keep them together): a click on a word that destroys, sends or pays,
  # and a key that quits or deletes, ask; nothing else does. Linux adds its own ways to quit and close: closing the
  # window asks unless it is all that was asked for and the window is known not to be a terminal.
  class VoicePlan
    RISKY_WORDS = /\b(delete|send|buy|pay|purchase|remove|erase|empty|submit|post|sign\s+out|log\s*out|shut\s+down|
                    restart|check\s*out|clear|archive|discard|reset|trash|
                    (?:cancel|end|close|deactivate)[[:space:]]+(?:[^[:space:]]+[[:space:]]+){0,4}
                    (?:subscription|membership|account|trial|booking|reservation|appointment)s?|
                    cancel[[:space:]]+(?:[^[:space:]]+[[:space:]]+){0,4}plan)\b/ix
    # [modifiers, key]: Command-Q, Command-Delete and Command-Backspace on the Mac; Ctrl-Q, Alt-F4 and Delete here,
    # which in a file manager moves to the trash (Shift-Delete deletes for good). Any Super chord asks too: the
    # desktop takes those, to open a terminal, close a window or change workspace, and the steps after it go there.
    RISKY_KEYS = [[%w[super], %w[q delete backspace]], [%w[ctrl], %w[q]], [%w[alt], %w[f4]], [[], %w[delete]]].freeze
    # Window classes of terminals, which may close without asking while something runs in them (foot does, and
    # Omarchy's Ghostty is set to). Omarchy opens its text programs in terminals of class org.omarchy.NAME and TUI.*.
    TERMINAL = /term|tty|\A(?:org\.omarchy|tui)\.|
                (?:\A|\.)(?:foot(?:client)?|konsole|yakuake|ptyxis|kgx|console|tilix|terminator|guake|rio|warp|contour|
                hyper|st|st-256color|urxvt|rxvt|cosmic-?term|blackbox|tabby|zutty|havoc)\z/ix
    NAMES = { "super" => "Super", "ctrl" => "Ctrl", "alt" => "Alt", "shift" => "Shift", "space" => "Space",
              "BackSpace" => "Backspace", "Delete" => "Delete", "Page_Down" => "Page Down", "Page_Up" => "Page Up",
              "bracketleft" => "[", "bracketright" => "]", "plus" => "+", "minus" => "-" }.freeze

    attr_reader :request, :batch, :app, :steps

    # window: the window it is for, as Hyprland describes it.
    def initialize(request:, batch:, app:, window: {})
      @steps = JSON.parse(batch)
      raise ArgumentError, "no steps" unless @steps.is_a?(Array) && @steps.any? && !app.to_s.empty?

      @request = request
      @batch = batch
      @app = app
      @classes = window.values_at("class", "initialClass").map(&:to_s).reject(&:empty?)
    rescue JSON::ParserError
      raise ArgumentError, "the preview was not steps"
    end

    def summary = steps.map { words(_1) }.join("\n")
    def risky? = steps.any? { risky_step?(_1) }

    # Whether every step is a Super chord, which the desktop takes: all that may go out with no window in front.
    def desktop_only?
      steps.all? { |step| step["action"] == "key" && step["key"].to_s.downcase.split("+")[...-1].include?("super") }
    end

    # Whether a step reads the screen: the panel must not be in the picture.
    def looks? = steps.any? { %w[click wheel].include?(_1["action"]) }

    # What the panel says afterwards: the steps in words, unless the tool had something to add.
    def report(output)
      lines = output.to_s.split("\n")
      lines.all? { _1.match?(/ ok(?: at \S+)?\z/) } ? "✓ #{summary}" : output
    end

    private

    # An app that says no class may be a terminal too.
    def terminal? = @classes.empty? || @classes.any? { _1.match?(TERMINAL) }

    def words(step)
      case step["action"]
      when "click"
        verb = if step["button"] == "right" then "Right-click"
               elsif step["count"] == 2 then "Double-click"
               else "Click"
               end
        "#{verb} “#{step["says"]}”"
      when "key" then "Press #{spelled(step["key"].to_s)}"
      when "hide" then "Hide #{step["app"]}"
      when "close" then "Close the window"
      when "type" then "Type “#{step["text"].to_s.gsub("\n", "⏎")}”"
      when "wheel" then ScrollPhrase.words(step)
      when "open" then "Open #{[step["url"], step["app"]].compact.join(" in ")}"
      else step["action"].to_s
      end
    end

    def spelled(combo)
      combo.split("+").map { |part| NAMES[part] || (part.length == 1 ? part.upcase : part) }.join("-")
    end

    def risky_step?(step)
      case step["action"]
      when "click" then step["says"].to_s.match?(RISKY_WORDS)
      when "close" then steps.length > 1 || terminal?
      when "key"
        *held, key = step["key"].to_s.downcase.split("+")
        held.include?("super") || RISKY_KEYS.any? { |mods, keys| (mods - held).empty? && keys.include?(key) }
      else false
      end
    end
  end
end
