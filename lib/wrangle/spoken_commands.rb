# frozen_string_literal: true

require "uri"
require_relative "voice_plan"

module Wrangle
  # Whole voice requests, before splitting at commas and conjunctions. Never used for agent steps.
  class SpokenCommands
    class Invalid < Error; end

    PAGES = {
      display: %w[displays monitor monitors screen], wifi: ["wi-fi", "wi fi"], bluetooth: ["blue tooth"],
      sound: %w[audio],
      network: %w[networks], vpn: ["v p n"], battery: %w[energy power], general: [], about: ["about this mac"],
      update: ["software update", "software updates"], storage: ["disk storage"], accessibility: [], appearance: [],
      controlCenter: ["control centre", "menu bar", "menubar"], desktop: ["desktop and dock", "dock"],
      screenSaver: %w[screensaver], wallpaper: %w[wallpapers], notifications: %w[notification], focus: [],
      screenTime: [], lockScreen: [], privacy: ["privacy and security", "security and privacy", "security"],
      recording: ["screen recording", "screen and system audio recording", "screen recording privacy",
                  "privacy screen recording"],
      accessibilityPrivacy: ["privacy accessibility", "accessibility permissions"],
      microphone: ["mic", "microphone privacy", "privacy microphone"],
      touchID: ["touch id", "touch id and password", "password"],
      users: ["users and groups"], accounts: ["internet accounts"], keyboard: [], mouse: [], trackpad: ["track pad"],
      printers: ["printer", "printers and scanners", "scanners"], date: ["date and time", "time"],
      language: ["language and region", "region"], login: ["login items", "login items and extensions"],
      sharing: [], timeMachine: []
    }.each_with_object({}) do |(id, names), pages|
      canonical = id.to_s.gsub(/([a-z])([A-Z])/, '\1 \2').downcase
      [canonical, *names].each { |name| pages[name] = id.to_s }
    end.freeze
    MORE = /\b(?:and|then|instead|afterwards|but|also)\b|[,;]|[.!?]\s/i
    OPEN = /\A(?:open|go to) (.+)\z/i
    CHORD = /\A(?:(?:ok(?:ay)?|alright),? +)?(command|control|option) ([a-z]+|[0-9])[.!?]?\z/
    SEARCH = /\A(?:google |search (?:google|the web) for )(.+)\z|\Asearch (.+) on google\z/i
    UNDO = /\A(?:undo(?: that)?|put (?:it|them) back|restore)\z/i

    def self.utf8(request)
      text = request.to_s.dup.force_encoding(Encoding::UTF_8)
      raise Instant::NotUnderstood, "the request is not valid UTF-8" unless text.valid_encoding?

      text
    end

    CORRECTION = /\A(?:open|go\ to|switch\ to)\ (?:(?!\b(?:and|then)\b)[\p{L}\p{N}\ _-])+[,.]?\ no[,.]?[ ]
      (?:(?:open|go\ to|switch\ to)\ )?
      ([\p{L}\p{N}_-]+(?:\ (?!and\ |then\ )[\p{L}\p{N}_-]+){0,4})\.?\z/ix
    NO_NAME = /\A(?:stop|wait|cancel|never\ ?mind|leave|delete|send|close|quit|hide|click|press|type
      |don|do|it|that|this|open|go)\b/ix

    NO_LAYOUT = /\A(?:click|press|hit|button|type|write|say|dictate|he|she|when|if|why|how|did|never|don't) /i

    # "open Atlas, no, open Glim" is "open Glim".
    def self.named_opening(words)
      name = words[CORRECTION, 1] or return words
      raise Instant::NotUnderstood if name.match?(NO_NAME)

      "open #{name}"
    end

    # After "click Next, no, ..." these take the click back or lead elsewhere; none is the control to press instead.
    NO_CONTROL = /\A(?:actually|sorry|no|not|instead|never|and|then|scroll|on
      |thanks?|nothing|none|forget|hold|ok|okay|undo|nope|please)\z/ix

    # Resolve only a single, unambiguous replacement before splitting into commands.
    # In particular, never let a sentence break turn a correction into a label and a key.
    def self.corrected_action(words)
      if (scroll = words.match(/\Ascroll (?:up|down)[,.] no, (?:scroll )?(up|down)\.?\z/i))
        return "scroll #{scroll[1]}"
      end

      labels = words.split(/\bclick\s+(?:on\s+)?/i).drop(1)
      correction = /.+?(?:[,.!?]\s*(?:no|wait|stop|actually|sorry)\b|\s+no[,;]?\s+)/i
      return words unless labels.any? { _1.match?(correction) }

      click = words.match(/\Aclick ([\p{L}\p{N}_-]+), no, (?:click )?([\p{L}\p{N}_-]+)\.?\z/i)
      raise Instant::NotUnderstood unless click&.captures&.none? do |name|
        name.match?(NO_NAME) || name.match?(NO_CONTROL)
      end

      "click #{click[2]}"
    end

    attr_reader :warning

    def initialize(front, voice)
      @front = front
      @voice = voice
    end

    # Use the same validated snapshot as the planner, never a second read after planning.
    def pause_rules
      settings = config
      return unless settings

      { links: settings.links, pages: PAGES }
    end

    def steps(words, raw:)
      shortcut = modifier_digit(self.class.utf8(raw).strip.downcase)
      return shortcut if shortcut

      words = words.sub(/[?!.]\z/, "")
      return undo(words) if words.match?(UNDO)

      program = heard_program(words)
      return program if program
      return search(words) if words.match?(/\A(?:google|search) /i)

      layout(words) || destination(words[OPEN, 1])
    end

    # Whole short dictations only, never a fragment of a command, a batch or agent typing.
    PROGRAMS = { "envy m" => "nvim", "in them" => "nvim", "en vim" => "nvim", "vimm" => "vim",
                 "ell ess" => "ls", "pie thon" => "python" }.freeze

    private

    def heard_program(words)
      heard = words[/\Atype ([a-z]+(?: [a-z]+)?)\z/i, 1]&.downcase
      program = PROGRAMS[heard] or return
      command = heard.split.first
      return if ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).any? { File.executable?(File.join(_1, command)) }

      front = @front.respond_to?(:call) ? @front.call : @front
      return unless AgentGuard::TERMINALS.include?(front.to_s.downcase)

      @warning = "Heard “#{heard}”, typing “#{program}”"
      [{ "action" => "type", "text" => program }]
    end

    # Before removing fillers or splitting steps: homophones belong to this whole utterance only.
    def modifier_digit(raw)
      modifier, word = raw.match(CHORD)&.captures
      return unless modifier
      return if modifier == "control" && %w[for to too won ate].include?(word)
      return if modifier != "command" && (!@front.is_a?(String) || @front.empty? || @front.match?(VoicePlan::TERMINAL))

      digit = { "for" => 4, "ate" => 8, "won" => 1 }[word] || Instant::DIGITS[word] || word[/\A[0-9]\z/]
      [{ "action" => "key", "key" => "#{Instant::MODIFIERS.fetch(modifier)}+#{digit}", "wait" => 0.2 }] if digit
    end

    def config
      return if @warning

      @config ||= @voice&.call
    rescue DriverError => e
      @warning = "Voice links and aliases disabled: #{e.message}"
      nil
    end

    def alias_for(name) = config&.app_aliases&.fetch(name.downcase, nil)

    def undo(words)
      home = ENV.fetch("WRANGLE_HOME") { File.join(Dir.home, ".wrangle") }
      path = File.join(home, "window-undo.json")
      explicit = words.match?(/\Aput /i)
      return [{ "action" => "undo-placement" }] if File.file?(path) && (explicit || recent?(path))
      if words.match?(/\Aundo/i) && recent?("#{path}.done")
        raise Invalid, "Already restored the last layout; no Command-Z sent"
      end
      return if words.match?(/\A(?:undo|restore)\z/i)
      return [{ "action" => "key", "key" => "super+z", "wait" => 0.3 }] if words.casecmp?("undo that")

      raise Invalid, "No window placement to undo"
    end

    def recent?(path)
      saved = File.mtime(path)
      (0..30).cover?(Time.now - saved) && saved.to_f > ENV["WRANGLE_VOICE_INPUT"].to_f
    rescue Errno::ENOENT
      false
    end

    def layout(words)
      return if words.match?(NO_LAYOUT)

      pair = words.match(/\A(?:put|move|open) (.+?) and (.+?) side by side\z/i)
      return place(pair[1], "left") + place(pair[2], "right") if pair

      short = words.match(/\A(.+?) (left|right),\s*(.+?) (left|right)\z/i)
      return place(short[1], short[2]) + place(short[3], short[4]) if short

      # Recognition sometimes joins the verb to the name. Strip only the
      # verb; the Mac tool resolves the remaining words before moving anything.
      joined = words.match(/\A[phb](?:u|oo)[dt]([a-z]+(?: [a-z]+){0,2}) on the (left|right)\z/i)
      return place(joined[1], joined[2]) if joined

      named_moves(words)
    end

    def named_moves(words)
      parts = words.split(/,? and /i)
      return unless parts.size == 2 || (parts.one? && words.match?(/\A(?:move|put|open) /i))

      moves = parts.map do |part|
        name, position = part.match(/\A(?:(?:put|move|open) )?(.+?) (?:on|to|in|into|at) (?:the )?(.+)\z/i)&.captures
        return nil unless name && position && position_for(position)
        return nil if name.match?(/\A(?:it|this|that|(?:this |that |the )?window|(?:the )?(?:mouse|pointer|cursor))\z/i)

        place(name, position)
      end
      moves.flatten(1)
    end

    def position_for(position)
      said = WindowWords.plain(position.downcase).sub(WindowWords::TAIL, "")
      return "#{said}-half" if %w[left right].include?(said)

      edge = said[/\A(left|right|top|bottom) edge\z/, 1]
      return "move-#{edge}" if edge

      WindowWords::NAMES[said]
    end

    def place(name, position)
      app = name.sub(/\Athe /i, "").sub(/ (?:app|terminal)\z/i, "")
      if !app.match?(Instant::APP) || TabPhrase.not_an_app?(app) || app.match?(Instant::HOST) ||
         app.match?(/\b(?:if|never|not|then|and|don't|please|told|put|move|open|write|type|say|search|google for)\b/i)
        raise Instant::NotUnderstood
      end

      raise Instant::NotUnderstood if app.match?(/\A(?:file|folder|document|selection|tab|link)\z/i)

      app = alias_for(app) || app

      [{ "action" => "open", "app" => app }, { "action" => "place", "to" => position_for(position) }]
    end

    def search(words)
      return if words.match?(MORE)

      body, browser = words.match(/\A(.+?) (?:in|using|with) (.+)\z/i)&.captures
      named = TabPhrase.browser(browser) if browser
      match = (named ? body : words).match(SEARCH) or return
      query = match[1] || match[2]
      return unless query && !query.match?(/\A(?:is|was|has|will|can|does|said|for|it|this|that|the screen)\b/i)

      browser = named || (TabPhrase.browser(@front) if @front.is_a?(String))
      [{ "action" => "open", "url" => "https://www.google.com/search?q=#{URI.encode_www_form_component(query)}",
         "app" => browser }.compact]
    end

    def destination(name)
      return unless name

      page = name[/\A(?:the )?(.+) settings\z/i, 1]
      id = PAGES[page.downcase.gsub(" & ", " and ").tr("‑", "-")] if page
      return [{ "action" => "settings", "to" => id }] if id

      link = own_link(name)
      return [{ "action" => "open", "url" => link }] if link
      return if name.match?(MORE)

      open_app_or_host(name)
    end

    def open_app_or_host(name)
      host = name.gsub(/ dot /i, ".")
      if host.match?(/\A[\w-]+(?:\.[\w-]+)*\.[a-z]{2,}\z/i)
        return [{ "action" => "open", "url" => "https://#{host.downcase}" }]
      end

      app = name[/\A(?:the )?(.+) app\z/i, 1]
      app = alias_for(app || name) || app
      [{ "action" => "open", "app" => app }] if app&.match?(Instant::APP) && !TabPhrase.not_an_app?(app)
    end

    def own_link(name)
      links = config&.links or return
      key = name.downcase.sub(/\A([\p{L}\p{N}_-]+),? my ?\1(?=\.| dot |\z)/, 'my \1')
      links[key] || (links[key.sub(/(?:\.| dot )com\z/, "")] if key.start_with?("my "))
    end
  end
end
