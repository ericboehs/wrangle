# frozen_string_literal: true

require_relative "window_words"

require "json"
require_relative "errors"
require_relative "request_split"
require_relative "scroll_phrase"
require_relative "seek_phrase"
require_relative "select_phrase"
require_relative "spoken"
require_relative "spoken_commands"
require_relative "tab_phrase"
require_relative "video_sound"

module Wrangle
  # Plain requests that need no model: "next tab", "press ctrl+s", "click Save", "type \"hi\" then press
  # enter". Each phrase is looked up, never interpreted, and becomes steps for `wrangle vnc steps`. A
  # request with any part that is not understood is refused whole, before anything is sent.
  class Instant
    class NotUnderstood < Error; end
    # A click whose target is told by what it is like, not by its label.
    class Describes < NotUnderstood; end
    # Plain enough, but never done, however it is worded.
    class Never < NotUnderstood; end

    # phrase => [Linux key, macOS key]
    KEYS = {
      "next tab" => %w[ctrl+Tab ctrl+Tab], "previous tab" => %w[ctrl+shift+Tab ctrl+shift+Tab],
      "new tab" => %w[ctrl+t super+t], "close tab" => %w[ctrl+w super+w],
      "close window" => %w[super+w super+w],
      "reopen tab" => %w[ctrl+shift+t super+shift+t],
      "reload" => %w[ctrl+r super+r], "back" => %w[alt+Left super+bracketleft],
      "forward" => %w[alt+Right super+bracketright],
      "zoom in" => %w[ctrl+plus super+plus], "zoom out" => %w[ctrl+minus super+minus],
      "actual size" => %w[ctrl+0 super+0],
      "undo" => %w[ctrl+z super+z], "redo" => %w[ctrl+shift+z super+shift+z],
      "copy" => %w[ctrl+c super+c], "paste" => %w[ctrl+v super+v], "cut" => %w[ctrl+x super+x],
      "select all" => %w[ctrl+a super+a], "save" => %w[ctrl+s super+s], "find" => %w[ctrl+f super+f],
      "scroll down" => %w[Page_Down Page_Down], "scroll up" => %w[Page_Up Page_Up],
      "scroll to top" => %w[ctrl+Home super+Up], "scroll to bottom" => %w[ctrl+End super+Down]
    }.freeze
    ALSO = {
      "prev tab" => "previous tab", "last tab" => "previous tab", "refresh" => "reload",
      "page down" => "scroll down", "page up" => "scroll up", "reset zoom" => "actual size",
      "select everything" => "select all",
      "close the window" => "close window", "close this window" => "close window",
      **%w[copy cut paste].flat_map { |verb| %w[it this that].map { |what| ["#{verb} #{what}", verb] } }.to_h,
      "copy the selection" => "copy", "cut the selection" => "cut", "paste here" => "paste",
      "paste it here" => "paste", "paste that here" => "paste"
    }.freeze
    KEY_NAMES = {
      "enter" => "Return", "return" => "Return", "escape" => "Escape", "esc" => "Escape", "tab" => "Tab",
      "space" => "space", "backspace" => "BackSpace", "delete" => "Delete", "forward delete" => "Delete",
      "up" => "Up", "down" => "Down",
      "left" => "Left", "right" => "Right", "home" => "Home", "end" => "End",
      "page up" => "Page_Up", "page down" => "Page_Down"
    }.freeze
    MODIFIERS = {
      "ctrl" => "ctrl", "control" => "ctrl", "shift" => "shift", "alt" => "alt", "option" => "alt",
      "super" => "super", "cmd" => "super", "command" => "super", "win" => "super"
    }.freeze
    DIGITS = %w[zero one two three four five six seven eight nine]
             .each_with_index.to_h.merge("to" => 2, "too" => 2).freeze
    CLICKS = { "click" => {}, "double click" => { "count" => 2 }, "right click" => { "button" => "right" } }.freeze
    FILLER = /\A(?:(?:please|now|go to|go|switch to|open|do|the|an?)\s+)+/
    LEAD_IN = Spoken::LEAD_IN
    THE_APP = /\A((?:open|launch|switch\s+to)\b.*?),\s*the\s+(?:desktop\s+|mac\s+)?app[.?!]*\z/i
    HESITATION = /(?<![.-])\b(?:um+|uh+)\b(?![.-]\w),?\s*/i
    HOST = %r{\A(?:https?://)?(?:localhost|\d+(?:\.\d+){3}|[a-z0-9-]+(?:\.[a-z0-9-]+)*\.[a-z]{2,})
              (?::\d+)?(?:[/?#]\S*)?\z}ix
    LOCAL = /\A(?:localhost|\d)/i
    # "github.com in Safari", "github.com in a new tab": an address and where to open it.
    IN_BROWSER = /\A(?<address>\S+)\s+(?:in|with|using)\s+(?:(?:my|the)\s+)?(?<browser>\S.*?)(?:\s+app)?\z/i
    OPEN = /\A(?:open|go to|launch|start)\s+(.+)\z/i
    # file:, javascript: and the like, a path, or an address with a user name.
    OTHER_PLACE = %r{\A(?:(?!https?://)[a-z][a-z0-9+.-]*:[^\s\d]|/|~|https?://[^/\s]*@)}i
    # "report.pdf in Chrome" is a file, though md and zip end addresses too: those need their https://.
    FILE = %r{\A[^/:]+\.(?:pdf|md|txt|rtf|docx?|xlsx?|pptx?|csv|html?|json|zip|png|jpe?g|gif|mov|mp[34])\z}i
    TAB_TO = /\Aa\s+new\s+tab\s+(?:to|for|with|at)\s+(?=\S+\.\S+\z)/i
    ANY_BROWSER = /\A(?:(?:default|web)\s+)?browser\z|\A(?:an?\s+)?new\s+tab\z/i
    APP = /\A[\p{L}\p{N}][\p{L}\p{N} ._-]{0,40}\z/
    HIDE_FRONT = /\Ahide(?:\s+(?:it|this|(?:this|the) (?:app|window)))?\.?\z/i
    HIDE_APP = /\Ahide\s+(?!(?:the|this|that|my|all|others?)\b)(.+?)\.?\z/i
    # On this computer an app is brought forward by opening it. "focus on the search bar" is not an app.
    FOCUS = /\A(?:switch to|focus(?: on)?|bring up)\s+(?!(?:the|this|that|my|a|an|on)\b)(\S+(?:\s+\S+){0,2})\z/i
    MAX_STEPS = 16
    QUOTED = /\A(?:"[^"]*"|“[^”]*”)\z/
    # Several quoted pieces, such as "a", "b": the outer marks are no pair. In "say "hi" now" they are.
    PIECES = /\A(?<piece>"[^\s"](?:[^"]*[^\s"])?"|“[^\s”](?:[^”]*[^\s”])?”)(?:[\s,][^"“”]*\g<piece>)+\z/
    # 'click the second "Add to cart"': one of several places that say it, counted from the top.
    WHICH = /\A(?:the\s+)?(?<number>#{(SelectPhrase::NUMBERS.keys - ["only"]).join("|")}|[1-9]\d{0,2}(?:st|nd|rd|th))\s+
             (?<says>"[^"]+"|“[^”]+”)\z/ix
    # A target told by what it is like or where it stands, which takes eyes: "the one with the M6 chip in the title",
    # "the second Add to cart", "the top result". Speech writes names with capitals, so "The Last Kingdom", "First
    # Name" and "The One Show" stay labels.
    THING = "(?:ones?|results?|links?|buttons?|items?|options?|entry|entries|rows?|pictures?|images?|photos?|videos?|" \
            "titles?|products?|articles?|stor(?:y|ies)|posts?|messages?|emails?|tabs?|icons?|box|field|checkbox)"
    ORDINAL = "(?:first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|last|\\d+(?:st|nd|rd|th))"
    DESCRIBES = [
      /\A(?:the|this|that)\s+ones?\z/,
      /\A(?:the|this|that|an?|any)\s+(?:\S+\s+){0,2}?#{THING}\s+
         (?:with|without|that|which|whose|who|where|saying|says|called|named|containing|showing|about|from|for|by|
            in|on|at|under|below|above|next\s+to|beside|near)\s/x,
      /\Athe\s+(?:very\s+)?#{ORDINAL}\s/,
      /\Athe\s+(?:top|bottom|upper|lower|topmost)\s+(?:\S+\s+)?#{THING}\z/,
      /\A(?:#{ORDINAL}|top|bottom)\s+(?:one|result|link|button)\z/
    ].freeze

    # here: on this computer itself, which opens apps and addresses without a launcher or an address bar.
    # front: the app the first step acts in, when it is known, or a callable that finds it out when that matters.
    def initialize(mac: false, launcher: nil, here: false, linux: false, front: nil, watch: nil, voice: nil)
      @voice = voice
      @here = here
      @mac = (mac || here) && !linux
      @linux = linux
      @front = front
      @watch = watch
      @launcher = launcher || ("super+space" if mac)
    end

    def voice_warning = @commands&.warning
    def pause_rules = @commands&.pause_rules

    def steps(request, by_sound: false, spoken: by_sound)
      # Ruby reads the command line as plain bytes when the shell names no language.
      raw = SpokenCommands.utf8(request).strip
      if spoken && @here && @mac
        shortcut = modifier_digit(raw)
        return shortcut if shortcut
      end
      original = without_lead_in(raw)
      if spoken && @here && @mac
        original = SpokenCommands.corrected_action(original)
        @commands = SpokenCommands.new(@front, @voice)
        direct = @commands.steps(original)
        return direct if direct

        original = original.sub(/\A((?:open|go to) .+)\?\z/i, '\1')
      end
      words = @here && @mac ? SpokenCommands.named_opening(original) : original
      bar = AddressPhrase.step(words) if @here && @mac
      return [bar] if bar

      steps = plan_parts(split(words), by_sound)
      raise NotUnderstood, "expected an app name" if words != original && steps.first["action"] != "open"
      raise NotUnderstood, "that is #{steps.length} steps; #{MAX_STEPS} is the most" if steps.length > MAX_STEPS

      raise Never, "skip at most 10 minutes per request" if steps.sum { _1.fetch("seconds", 0).abs } > 600

      steps
    end

    private

    # Before removing fillers or splitting steps: homophones belong to this whole utterance only.
    def modifier_digit(raw)
      modifier, word = raw.downcase.match(/\A(?:(?:okay|alright),? +)?(command|control|option) ([a-z]+|[0-9])[.!?]?\z/)&.captures
      return unless modifier

      digit = { "for" => 4, "ate" => 8, "won" => 1 }[word] || DIGITS[word] || word[/\A[0-9]\z/]
      pressed("press #{modifier} #{digit}") if digit
    end

    def plan_parts(parts, by_sound)
      raise NotUnderstood, "nothing to do" if parts.empty?

      parts = scroll_in(parts) || parts
      @now = @front
      @alone = parts.one?
      @spoken_open = by_sound && @alone
      parts.flat_map { |part| part_steps(part).each { |step| follow(step) } }
    end

    # Which app the next step acts in: an address opens in a browser.
    def follow(step)
      @now = step["app"] if step["action"] == "open"
    end

    # "Alright, can you open Notes, please?" is "open Notes". Words to type are kept as said.
    def without_lead_in(request)
      said = request.sub(LEAD_IN, "")
      return said if said.match?(/\btype\b/i)

      said = said.sub(THE_APP, '\1')
      return said if said.match?(/["“]/)

      said = said.sub(/,?\s+please[.?!]*\z/i, "")
      # In “click uh Billing” the uh is a pause. In “click Uh” it is the whole label.
      return said if said.match?(/\A(?:(?:double|right) )?click\s+(?:on\s+)?(?:uh+|um+)\z/i)

      said.gsub(HESITATION, "")
    end

    # Splits at "then", "and" and commas, but never inside quotes, and in words to type only before a command.
    def split(request)
      quotes = []
      masked = request.gsub(/"[^"]*"|“[^”]*”/) { |quote| quotes.push(quote) && "\u0000#{quotes.length - 1}\u0000" }
      RequestSplit.parts(masked.gsub(ScrollPhrase::PAUSE, '\k<scroll> '))
                  .map { |part| part.gsub(/\u0000(\d+)\u0000/) { quotes[Integer(Regexp.last_match(1))] }.strip }
                  .reject(&:empty?)
    end

    # Only a complete scroll with an app, never an address or a fragment of a longer order.
    def scroll_in(parts)
      return unless @here && @mac

      ScrollPhrase.in_app(parts) do |app|
        app.match?(APP) && !app.match?(HOST) && opened("open #{app}") == [{ "action" => "open", "app" => app }]
      end
    end

    def part_steps(part)
      phrase = part.downcase.delete_suffix(".").squeeze(" ")
      playback(phrase.sub(/[.?!]+\z/, "")) || tab(phrase) || named_key(phrase) || placed(phrase) ||
        pressed(phrase) || typed(part) || clicked(part) || (@here && @mac && MenuPhrase.steps(part, alone: @alone)) ||
        selected(part) || hidden(part) ||
        opened(part.delete_suffix(".")) || unknown(part)
    end

    # In a longer request a bare "pause" may mean a wait ("scroll, pause, scroll"): there it takes "the video".
    def playback(phrase)
      return unless @here && @mac

      case phrase
      when "press play", "press pause", "play the youtube video" then transport_click(phrase)
      when /\A(pause|play|resume) (the video|the youtube video|youtube|spotify|apple music|music|the music|the song)\z/
        verb, target = Regexp.last_match.captures
        app = case target
              when "the video", "the youtube video", "youtube" then "YouTube"
              when "spotify" then "Spotify"
              when "music", "apple music" then "Music"
              else "the music"
              end
        [{ "action" => verb == "pause" ? "pause" : "play", "app" => app }]
      when "pause", "pause it", "pause that", "pause this", "hit pause" then [{ "action" => "pause" }] if @alone
      when "play", "play it", "hit play" then [{ "action" => "play" }] if @alone
      else SeekPhrase.read(phrase, alone: @alone, focused: @watch) || (VideoSound.read(phrase) if @alone)
      end
    end

    def transport_click(phrase)
      clicked(phrase == "press pause" ? "click pause" : "click play") if @alone
    end

    def unknown(part) = raise NotUnderstood, "#{part.inspect} is not something wrangle does without a model"

    # Linux browsers take Alt and a digit; the Command key's place there belongs to the desktop.
    def tab(phrase)
      which, app = TabPhrase.read(phrase)
      return unless which

      numbered!(which) if @mac && !app

      key = case which
            when Integer, :last then "#{@mac ? "super" : "alt"}+#{which == :last ? 9 : which}"
            else KEYS.fetch("#{which} tab")[@mac ? 1 : 0]
            end
      opening = app ? opened("open #{app_name(app)}") : []
      [*opening, { "action" => "key", "key" => key, "wait" => 0.3 }] if opening
    end

    # Elsewhere Command and a digit does something else, such as setting a paragraph's style in Mail.
    def numbered!(which)
      return unless which.is_a?(Integer) || which == :last

      @now = @now.call if @now.respond_to?(:call)
      return if @now.nil? || TabPhrase.tabbed?(@now)

      raise Never, "#{@now} is not known to have tabs that a key picks by number"
    end

    def app_name(app) = @mac ? TabPhrase::SHORT.fetch(app, app) : app

    def named_key(phrase)
      [phrase, phrase.sub(FILLER, "")].each do |words|
        words = ALSO.fetch(words, words)
        scroll = ScrollPhrase.step(words)
        return scrolled(scroll) if scroll

        # By its address, so no desktop shortcut that may be bound to something else.
        return [{ "action" => "close", "wait" => 0.3 }] if @here && @linux && words == "close window"

        keys = KEYS[words]
        return [{ "action" => "key", "key" => keys[@mac ? 1 : 0], "wait" => 0.3 }] if keys
      end
      nil
    end

    def placed(phrase)
      [WindowWords.step(phrase)].compact.then { _1 if _1.any? } if @here && @mac
    end

    # On this computer a scroll is a turn of the wheel over the window: Page Down does nothing until the page has the
    # keyboard, which a browser that has just opened often has not given it. A guest gets the key, which knows no
    # amounts.
    def scrolled(step)
      return [step] if @here
      return if step["by"]

      way = step["to"]
      keys = KEYS.fetch(%w[top bottom].include?(way) ? "scroll to #{way}" : "scroll #{way}")
      [{ "action" => "key", "key" => keys[@mac ? 1 : 0], "wait" => 0.3 }]
    end

    def pressed(phrase)
      words = phrase[/\A(?:press|hit)\s+(?:the\s+)?(.+?)(?:\s+key)?\z/, 1] or return
      *held, last = words.include?("+") ? words.split(/\s*\+\s*/) : modified(words)
      held = held.map { |name| MODIFIERS[name] }
      last = spoken_digit(last) if held.any?
      key = KEY_NAMES[last] || (last if last&.match?(/\A(?:[a-z0-9]|f(?:[1-9]|1[0-2]))\z/))
      return unless key && held.all?

      # A Mac keyboard's own delete key.
      key = "BackSpace" if @mac && last == "delete"
      key = key.upcase if key.match?(/\Af\d/)
      [{ "action" => "key", "key" => [*held, key].join("+"), "wait" => 0.2 }]
    end

    def spoken_digit(word)
      @here && @mac && DIGITS.key?(word) ? DIGITS[word].to_s : word
    end

    def modified(words)
      held = words.split.take_while { |word| MODIFIERS.key?(word) }
      [*held, words.split.drop(held.length).join(" ")]
    end

    def typed(part)
      text = part[/\Atype\s+(.+)\z/im, 1] or return
      [{ "action" => "type", "text" => text.match?(PIECES) ? text : unquote(text) }]
    end

    def clicked(part)
      verb, target = part.match(/\A((?:double |right )?click)\s+(?:on\s+)?(.+)\z/i)&.captures
      return unless verb

      # Speech ends a sentence with a full stop; one inside quotes, or an ellipsis, belongs to the name.
      target = target.sub(/(?<!\.)\.\z/, "")
      which = target.match(WHICH) unless @here && @linux
      label = unquote(which ? which[:says] : target)
      return if label.empty?

      describes!(target) unless which
      { "action" => "click", "says" => label, "number" => (SelectPhrase.number(which[:number]) if which),
        **CLICKS.fetch(verb.downcase), "wait" => 0.2 }.compact.then { [_1] }
    end

    def describes!(target)
      return if target.match?(QUOTED) || DESCRIBES.none? { target.sub(/\AThe\b/, "the").match?(_1) }

      raise Describes, "#{target.inspect} describes what to click, which takes eyes; give the exact words in " \
                       "quotes, such as click \"Save\" or, when several places say it, click the second \"Save\""
    end

    # Only on this Mac, which finds the text by accessibility or on the screen.
    def selected(part)
      [SelectPhrase.step(part)].compact.then { _1 if _1.any? } if @here && @mac
    end

    # Only on this Mac, which can hide an app by name without opening it; "hide" alone is Command-H.
    def hidden(part)
      return unless @here && @mac
      return [{ "action" => "key", "key" => "super+h", "wait" => 0.3 }] if part.match?(HIDE_FRONT)

      target = unquote(part[HIDE_APP, 1] || return)
      [{ "action" => "hide", "app" => target }] if target.match?(APP)
    end

    def named_site(part)
      name = part[/\Aopen\s+(.+)\z/i, 1] if @here && @mac
      AgentGuard::SITES[name.downcase]&.first if name
    end

    def opened(part)
      host = named_site(part)
      # Voice checks for an app or control first. The Mac tool still has the exact site before it guesses.
      return opened_here(@spoken_open ? part[OPEN, 1] : host) if host

      place = address(part[OPEN, 1]) if @here
      return opened_here(*place) if place

      target = to_open(part) or return

      name = unquote(target)
      # "the pricing page" is something on the screen, which the agent can look for.
      return if name == target && TabPhrase.not_an_app?(name)

      target = name
      return opened_here(target) if @here

      if target.match?(HOST)
        return [{ "action" => "key", "key" => @mac ? "super+l" : "ctrl+l", "wait" => 0.2 },
                { "action" => "type", "text" => "#{target}\n", "wait" => 1 }]
      end
      return unless target.match?(APP)

      raise NotUnderstood, "to open apps by name, set WRANGLE_VNC_LAUNCHER to the guest's launcher key" unless @launcher

      [{ "action" => "key", "key" => @launcher, "wait" => 0.7 },
       { "action" => "type", "text" => target, "wait" => 0.7 },
       { "action" => "key", "key" => "Return", "wait" => 1 }]
    end

    def to_open(part)
      target = part[OPEN, 1]&.sub(TAB_TO, "") || (part[FOCUS, 1] if @here)
      if target && unquote(target).match?(OTHER_PLACE)
        raise Never,
              "only apps and http or https addresses can be opened"
      end

      target
    end

    # "github.com in Safari": the address, and the browser when one is named. Nil for anything else.
    def address(target)
      found = target&.match(IN_BROWSER)
      return unless found && found[:address].match?(HOST) && !found[:address].match?(FILE)
      return [found[:address], nil] if found[:browser].match?(ANY_BROWSER)

      # Linux opens addresses in the default browser only.
      browser = TabPhrase.browser(found[:browser]) unless @linux
      [found[:address], browser] if browser
    end

    # The app's name is looked up before anything is opened, so a wrong one refuses the whole request.
    def opened_here(target, browser = nil)
      if target.match?(HOST)
        url = target.match?(%r{\Ahttps?://}i) ? target : "http#{"s" unless target.match?(LOCAL)}://#{target}"
        return [{ "action" => "open", "url" => url, "app" => browser }.compact]
      end
      [{ "action" => "open", "app" => target }] if target.match?(APP)
    end

    def unquote(text) = text[/\A["“](.*)["”]\z/m, 1] || text
  end
end
