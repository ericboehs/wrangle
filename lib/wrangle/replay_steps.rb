# frozen_string_literal: true

require "json"
require "uri"
require_relative "replay_steps_card"

module Wrangle
  # What may be saved from an agent run, and how a saved routine is read at replay time.
  class ReplaySteps
    class Invalid < Error; end

    ACTIONS = %w[open key choose click wheel select type].freeze
    FIELDS = {
      "open" => %w[action url app wait], "key" => %w[action key wait], "choose" => %w[action menu says wait],
      "click" => %w[action says number button count wait], "wheel" => %w[action to by wait],
      "select" => %w[action says to unit number wait], "type" => %w[action text wait]
    }.freeze
    POSITION = %w[ref x y from_ref from_y to_ref to_y].freeze
    MAX_STEPS = 12
    ROUTINE_FIELDS = %w[name request steps end].freeze
    ENTRY_FIELDS = %w[step app bundle site].freeze
    RAN_ENTRY_FIELDS = %w[step app bundle site said changed].freeze
    END_FIELDS = %w[app bundle site].freeze
    NAME_CHARS = /\A[\p{L}\p{N} '’]+\z/

    def self.check(data) = new(data).check

    def self.validate(routine)
      raise Invalid, "The saved task could not be read." unless routine.is_a?(Hash)

      extra = routine.keys.map(&:to_s) - ROUTINE_FIELDS
      raise Invalid, "The saved task has a field that is not allowed: #{extra.first}." if extra.any?

      raise Invalid, "The saved task has no name." unless routine["name"].is_a?(String)

      steps = routine["steps"]
      unless steps.is_a?(Array) && steps.size.between?(1, MAX_STEPS)
        raise Invalid, "The saved task needs 1 to 12 steps."
      end

      steps.each_with_index { |entry, index| validate_entry!(entry, index + 1, steps, index) }
      validate_end!(routine["end"])
      routine
    end

    def self.granted(routine)
      routine.fetch("steps").filter_map do |entry|
        step = entry["step"]
        url = step["url"] if step["action"] == "open"
        url if url && !url.include?("?") && !url.include?("#")
      end.uniq
    end

    def self.validate_entry!(entry, number, steps, index)
      raise Invalid, "Step #{number} could not be read." unless entry.is_a?(Hash)

      validate_entry_fields!(entry, number)
      step = entry["step"]
      raise Invalid, "Step #{number} could not be read." unless step.is_a?(Hash)

      action = validate_action!(step, number)
      validate_step_fields!(step, entry, action, number)
      validate_wait!(step, number)
      validate_site!(entry, action)
      validate_click_limits!(step, number) if action == "click"
      validate_click!(step, number, steps, index) if action == "click"
      validate_address!(step, number) if action == "open"
      validate_text!(step, number) if action == "type"
    end

    def self.validate_entry_fields!(entry, number)
      extra = entry.keys.map(&:to_s) - ENTRY_FIELDS
      raise Invalid, "Step #{number} has a field that is not allowed: #{extra.first}." if extra.any?
    end

    def self.validate_action!(step, number)
      action = step["action"]
      raise Invalid, "Step #{number} has no action." unless action.is_a?(String)
      raise Invalid, "Step #{number} is a #{action} step, which cannot be saved." unless ACTIONS.include?(action)

      action
    end

    def self.validate_step_fields!(step, entry, action, number)
      extra = step.keys.map(&:to_s) - FIELDS[action]
      extra -= POSITION if action == "click"
      raise Invalid, "Step #{number} has a field that is not allowed: #{extra.first}." if extra.any?
      raise Invalid, "Step #{number} has no app." if action != "open" && entry["app"].to_s.strip.empty?
    end

    def self.validate_wait!(step, number)
      return unless step.key?("wait")

      wait = step["wait"]
      raise Invalid, "Step #{number} has a wait that cannot be saved." if !wait.is_a?(Numeric) || wait.negative?
      raise Invalid, "Step #{number} waits more than 2 seconds, which cannot be saved." if wait > 2
    end

    def self.validate_site!(entry, action)
      return if action == "open"
      return unless AgentSite.browser?(entry["app"], entry["bundle"])
      return unless entry["site"].to_s.strip.empty?

      raise Invalid, "The page's address could not be read, so this was not saved."
    end

    def self.validate_click_limits!(step, number)
      button = step["button"]
      unless button.nil? || %w[left right].include?(button)
        raise Invalid, "Step #{number} clicks with a button that cannot be saved; only left and right can."
      end

      count = step["count"]
      return if count.nil?
      if count.is_a?(Integer) && count > 2
        raise Invalid, "Step #{number} clicks more than twice, which cannot be saved."
      end
      return if count.is_a?(Integer) && [1, 2].include?(count)

      raise Invalid, "Step #{number} has a click count that cannot be saved; one or two clicks only."
    end

    def self.validate_click!(step, number, steps, index)
      if step.keys.intersect?(POSITION)
        raise Invalid, "Step #{number} clicks by position on the page, which can change."
      end
      raise Invalid, "Step #{number} counts places on the page, which can change." if step["number"] || step["near"]

      return unless step["button"] == "right"

      following = steps[index + 1]&.fetch("step", nil)
      return if following.is_a?(Hash) && following["action"] == "click" && following["button"] != "right"

      raise Invalid, "Step #{number} is a right click whose menu item is not the next step."
    end

    def self.validate_address!(step, number)
      url = step["url"]
      return unless url

      uri = URI.parse(url)
      raise Invalid, "Step #{number} opens an address with a user name." if uri.userinfo || url.include?("@")

      scheme = uri.scheme&.downcase
      raise Invalid, "Step #{number} opens an address that is not http or https." unless %w[http https].include?(scheme)
      return unless uri.query

      query = URI.decode_www_form_component(uri.query)
      if sensitive?(uri.query) || sensitive?(query)
        raise Invalid, "Step #{number} opens an address whose query is sensitive."
      end
    rescue URI::Error, ArgumentError
      raise Invalid, "Step #{number} opens an address that cannot be read."
    end

    def self.validate_text!(step, number)
      raise Invalid, "Step #{number} types something that looks like a secret." if sensitive?(step["text"].to_s)
    end

    def self.validate_end!(ending)
      raise Invalid, "The saved task has no end." unless ending.is_a?(Hash)

      extra = ending.keys.map(&:to_s) - END_FIELDS
      raise Invalid, "The saved end has a field that is not allowed: #{extra.first}." if extra.any?
      raise Invalid, "The saved end could not be read." unless END_FIELDS.all? { ending[_1].is_a?(String) }
    end

    def self.sensitive?(text)
      AgentGuard.new(front: "Replay", run: nil, browser: nil).sensitive?(text.to_s)
    end

    def initialize(data)
      @data = data
    end

    def check
      raise Invalid, "The saved steps could not be read." unless @data.is_a?(Hash)

      extra = @data.keys.map(&:to_s) - %w[name request ran end]
      raise Invalid, "The saved task has a field that is not allowed: #{extra.first}." if extra.any?

      validate_name!(@data["name"])
      @name = @data["name"]
      @request = @data["request"].to_s
      @left_out = []
      kept = build_entries
      raise Invalid, "There are no steps to save." if kept.empty?

      prepend_open!(kept)
      raise Invalid, "That is #{kept.size} steps; #{MAX_STEPS} is the most that can be saved." if kept.size > MAX_STEPS

      check_kept_clicks!(kept)
      ending = clean_end(kept.last)
      routine = { "name" => @name, "request" => @request, "steps" => kept.map { output_entry(_1) }, "end" => ending }
      { "routine" => routine, "card" => ReplayStepsCard.lines(kept, ending), "left_out" => @left_out }
    end

    private

    def validate_name!(name)
      raise Invalid, "A name must be 2 to 6 words." unless name.is_a?(String)

      words = name.split(/ /, -1)
      unless name.length.between?(1, 40) && words.size.between?(2, 6) && words.none?(&:empty?) &&
             name.match?(NAME_CHARS)
        raise Invalid, "A name must be 2 to 6 words of letters, digits, spaces and apostrophes, up to 40 characters."
      end
      raise Invalid, "That name is for another device." if DeviceRequest.read(name)
      raise Invalid, "That name is something Wrangle already does." if understood?(name)
    end

    def understood?(name)
      steps = Instant.new(here: true).steps(name)
      return false if steps.size == 1 && steps.first["action"] == "open" && steps.first["app"] &&
                      !steps.first["url"] && !app_installed?(steps.first["app"])

      true
    rescue Instant::NotUnderstood
      false
    end

    def app_installed?(name)
      wanted = "#{name.to_s.downcase}.app"
      AgentNames::APP_DIRS.any? do |dir|
        File.directory?(dir) && Dir.children(dir).any? { _1.downcase == wanted }
      end
    end

    def build_entries
      kept = []
      @entries = @data["ran"]
      raise Invalid, "The saved steps could not be read." unless @entries.is_a?(Array)

      @entries.each_with_index { |entry, index| break unless append_entry?(kept, entry, index) }
      kept
    end

    # False stops the list: what the agent wrote is left out with everything after it.
    def append_entry?(kept, entry, index)
      step = raw_step!(entry, index)
      action = step["action"]
      clean = clean_step(step, action)
      if action == "type" && entry["said"] == false
        following = @entries.size - index - 1
        @left_out << if following.positive?
                       "the text the agent wrote and the #{following} steps after it"
                     else
                       "the text the agent wrote"
                     end
        return false
      end
      check_step_security!(clean, action, index + 1, entry)
      return true if entry["changed"] == false && action != "open"
      return true if action == "open" && repeats_open?(kept, clean)

      drop_before_open!(kept, entry, clean) if action == "open" && clean["url"]
      kept << entry_for(clean, entry, step)
      true
    end

    def raw_step!(entry, index)
      raise Invalid, "Step #{index + 1} could not be read." unless entry.is_a?(Hash) && entry["step"].is_a?(Hash)

      step = entry["step"]
      validate_ran_entry!(entry, index)
      action = validate_saved_action!(step, index)
      validate_saved_step!(step, entry, action, index)
      step
    end

    def validate_ran_entry!(entry, index)
      extra = entry.keys.map(&:to_s) - RAN_ENTRY_FIELDS
      raise Invalid, "Step #{index + 1} has a field that is not allowed: #{extra.first}." if extra.any?
    end

    def validate_saved_action!(step, index)
      action = step["action"]
      raise Invalid, "Step #{index + 1} has no action." unless action.is_a?(String)
      raise Invalid, "Step #{index + 1} is a #{action} step, which cannot be saved." unless ACTIONS.include?(action)

      action
    end

    def validate_saved_step!(step, entry, action, index)
      extra = step.keys.map(&:to_s) - FIELDS[action]
      extra -= POSITION if action == "click"
      raise Invalid, "Step #{index + 1} has a field that is not allowed: #{extra.first}." if extra.any?
      raise Invalid, "Step #{index + 1} has no app." if action != "open" && entry["app"].to_s.strip.empty?
    end

    def clean_step(step, action)
      step.slice(*FIELDS.fetch(action)).compact
    end

    def check_step_security!(step, action, number, entry)
      self.class.validate_wait!(step, number)
      self.class.validate_site!(entry, action)
      self.class.validate_click_limits!(step, number) if action == "click"
      if action == "open"
        self.class.validate_address!(step, number)
      elsif action == "type"
        self.class.validate_text!(step, number)
      end
    end

    def repeats_open?(kept, step)
      previous = kept.last
      return false unless previous && previous["step"]["action"] == "open"

      open_key(previous["step"]) == open_key(step)
    end

    def open_key(step) = step["url"] ? ["url", step["url"], step["app"].to_s] : ["app", step["app"].to_s]

    def drop_before_open!(kept, entry, step)
      if unnamed_open?(entry, step)
        kept.pop while kept.any? && AgentSite.browser?(kept.last["app"], kept.last["bundle"])
      else
        app, bundle = named_open(entry, step)
        kept.pop while kept.any? && same_browser?(kept.last, app, bundle)
      end
    end

    def unnamed_open?(entry, step)
      step["app"].to_s.empty? && entry["app"].to_s == "browser" && entry["bundle"].to_s.empty?
    end

    def named_open(entry, step)
      app = step["app"].to_s.empty? ? entry["app"].to_s : step["app"].to_s
      [app, entry["app"].to_s == app ? entry["bundle"].to_s : ""]
    end

    def same_browser?(entry, app, bundle)
      return AgentSite.normalize_app(entry["bundle"]) == AgentSite.normalize_app(bundle) if
        !bundle.empty? && !entry["bundle"].to_s.empty?

      AgentSite.normalize_app(entry["app"]) == AgentSite.normalize_app(app)
    end

    def entry_for(step, entry, raw)
      result = { "step" => step, "app" => entry["app"].to_s, "bundle" => entry["bundle"].to_s,
                 "site" => step["action"] == "open" ? "" : entry["site"].to_s }
      result["_position"] = true if step["action"] == "click" && (raw.keys & POSITION).any? { raw[_1] }
      result
    end

    def prepend_open!(kept)
      first = kept.first
      return if first["step"]["action"] == "open"

      app = first["app"]
      raise Invalid, "The first step is not in an app." if app.empty?

      kept.unshift("step" => { "action" => "open", "app" => app }, "app" => app,
                   "bundle" => first["bundle"], "site" => "")
    end

    def check_kept_clicks!(kept)
      kept.each_with_index do |entry, index|
        next unless entry["step"]["action"] == "click"

        number = index + 1
        raise Invalid, "Step #{number} clicks by position on the page, which can change." if entry["_position"]
        if entry["step"]["number"] || entry["step"]["near"]
          raise Invalid,
                "Step #{number} counts places on the page, which can change."
        end
        next unless entry["step"]["button"] == "right"

        following = kept[index + 1]&.fetch("step", nil)
        unless following.is_a?(Hash) && following["action"] == "click" && following["button"] != "right"
          raise Invalid, "Step #{number} is a right click whose menu item is not the next step."
        end
      end
    end

    def clean_end(last)
      ending = @data["end"]
      return { "app" => last["app"], "bundle" => last["bundle"], "site" => last["site"] } unless ending.is_a?(Hash)

      extra = ending.keys.map(&:to_s) - END_FIELDS
      raise Invalid, "The saved end has a field that is not allowed: #{extra.first}." if extra.any?

      { "app" => ending["app"].to_s, "bundle" => ending["bundle"].to_s, "site" => ending["site"].to_s }
    end

    def output_entry(entry)
      { "step" => entry["step"], "app" => entry["app"], "bundle" => entry["bundle"], "site" => entry["site"] }
    end
  end
end
