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

    # Someone else's bind on this key, which binding it here would replace.
    def taken?
      output, ok = @run.call("hyprctl", "binds", "-j")
      return false unless ok

      mask = @mods.sum { MASKS.fetch(_1) }
      JSON.parse(output).any? do |bound|
        bound["modmask"] == mask && bound["key"].to_s.casecmp?(@key) && bound["submap"].to_s.empty?
      end
    rescue JSON::ParserError, DriverUnavailable
      false
    end

    def bind
      return true if @bound
      return false if taken?

      @bound = lua(%(hl.bind(#{self.class.lua_string(keys)}, hl.dsp.exec_cmd(#{self.class.lua_string(@command)})))) ||
               keyword("bind", "#{@mods.join(" ")}, #{@key}, exec, #{@command}")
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
