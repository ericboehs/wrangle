# frozen_string_literal: true

require "json"
require "shellwords"

module Wrangle
  # A key bound for as long as Wrangle Voice needs it, at runtime only: the user's Hyprland config is never edited.
  # Hyprland 0.55 and later read Lua; older ones hyprlang, through `hyprctl keyword`.
  class HyprBind
    MODIFIERS = { "ctrl" => "CTRL", "control" => "CTRL", "alt" => "ALT", "option" => "ALT", "shift" => "SHIFT",
                  "super" => "SUPER", "cmd" => "SUPER", "command" => "SUPER", "win" => "SUPER" }.freeze
    MASKS = { "SHIFT" => 1, "CTRL" => 4, "ALT" => 8, "SUPER" => 64 }.freeze

    def initialize(chord, command, run: Hyprland::RUN)
      @mods, @key = self.class.parse(chord)
      @command = command
      @run = run
      @bound = false
    end

    # ctrl+alt+space: [["CTRL", "ALT"], "SPACE"].
    def self.parse(chord)
      *mods, key = chord.to_s.downcase.split("+").map(&:strip)
      raise ArgumentError, "a key such as ctrl+alt+space" if key.to_s.empty?

      [mods.map { |mod| MODIFIERS.fetch(mod) { raise ArgumentError, "unknown modifier: #{mod}" } }.uniq, key.upcase]
    end

    # The line for the user's config. Omarchy's bindings.lua has o.bind; hyprland.conf a bind line.
    def self.line(chord, command, lua: true)
      mods, key = parse(chord)
      return %(o.bind(#{lua_string([*mods, key].join(" + "))}, "Wrangle Voice", #{lua_string(command)})) if lua

      "bind = #{mods.join(" ")}, #{key}, exec, #{command}"
    end

    def self.lua_string(text) = %("#{text.gsub("\\") { "\\\\" }.gsub('"') { "\\\"" }}")

    def bound? = @bound

    # Someone else's bind on this key, which binding it here would replace. When Hyprland cannot say, it may be.
    def taken? = holder == :taken

    # A bind this app added and left behind when it was killed (its description says so) is taken over, so it is
    # let go of when this one ends. A bind that only runs the same command is the user's own config line: it
    # works as it is, and is never removed.
    def bind
      return true if @bound

      case holder
      when :ours then @bound = true
      when :same then true
      when :free then @bound = add
      else false
      end
    end

    # Lets go of this very command's bind if one is left from an app that was killed.
    def reclaim
      release if %i[ours same].include?(holder)
    end

    def unbind
      return unless @bound

      release
    end

    # Without asking whether it is bound: for a key whose press ran this app's command, which proves it is ours.
    def release
      lua(%(hl.unbind(#{self.class.lua_string(keys)}))) || keyword("unbind", "#{@mods.join(" ")}, #{@key}")
      @bound = false
    end

    private

    def keys = [*@mods, @key].join(" + ")
    def description = "Wrangle Voice: #{@command}"

    def add
      quote = self.class.method(:lua_string)
      code = "hl.bind(#{quote.call(keys)}, hl.dsp.exec_cmd(#{quote.call(@command)}), " \
             "{ description = #{quote.call(description)} })"
      lua(code) || keyword("bind", "#{@mods.join(" ")}, #{@key}, exec, #{@command}")
    end

    # :free, :ours (added by this app), :same (runs this command), or :taken (someone else's, or unknown).
    def holder
      output, ok = @run.call("hyprctl", "binds", "-j")
      return :taken unless ok

      mask = @mods.sum { MASKS.fetch(_1) }
      found = JSON.parse(output).select do |bound|
        bound["modmask"] == mask && bound["key"].to_s.casecmp?(@key) && bound["submap"].to_s.empty?
      end
      return :free if found.empty?

      return :ours if found.all? { _1["description"] == description }

      found.all? { _1["description"] == description || _1["arg"] == @command } ? :same : :taken
    rescue JSON::ParserError, DriverUnavailable
      :taken
    end

    # `hyprctl eval` answers "ok" or nothing when the code ran; older versions do not know eval.
    def lua(code)
      output, ok = @run.call("hyprctl", "eval", code)
      ok && (output.strip.empty? || output.strip == "ok")
    rescue DriverUnavailable
      false
    end

    def keyword(word, value)
      output, ok = @run.call("hyprctl", "keyword", word, value)
      ok && output.strip == "ok"
    rescue DriverUnavailable
      false
    end
  end
end
