# frozen_string_literal: true

require "optparse"

module Wrangle
  # `wrangle here …` and `wrangle do … --here|--app|--front` on a Linux desktop: this one.
  class HereCommand
    OK = 0
    STOPPED = 1
    USAGE = 2
    UNAVAILABLE = 5
    # A plain scroll, and as far as a very long page goes.
    NOTCHES = 8
    ENDS = { "top" => -120, "bottom" => 120 }.freeze

    HELP = <<~TEXT
      wrangle here - pictures, keys and clicks on this Linux desktop (Hyprland)

        wrangle here windows                     list the windows, the front one marked
        wrangle here screenshot OUT.png|jpg      a picture of the focused monitor
        wrangle here key COMBO                   such as ctrl+t, super+Return or Page_Down
        wrangle here type TEXT                   into whatever has the keyboard (TEXT - is stdin)
        wrangle here click X Y [--button left|right|middle] [--count N]
        wrangle here click-text NAME [--button ...] [--count N]
                                                 the text NAME on the front window, read off its picture
                                                 (needs the optional text reader; see wrangle doctor)
        wrangle here scroll NOTCHES [X Y] [--sideways]
                                                 down and right are positive; without a point it is
                                                 the middle of the front window

      X and Y are pixels of that picture. Nothing is sent while the screen is locked.
      For plain requests: wrangle do "new tab" --app chromium, wrangle do "click Save" --front
    TEXT

    LAUNCH = lambda do |*command|
      Process.detach(Process.spawn(*command, in: File::NULL, out: File::NULL, err: File::NULL, pgroup: true))
    rescue SystemCallError
      raise DriverUnavailable, "#{command.first} is not installed"
    end

    def initialize(desktop: nil, entries: DesktopEntries.new, launch: LAUNCH, sleeper: Kernel.method(:sleep),
                   out: $stdout, err: $stderr, input: $stdin, reader: nil)
      @desktop = desktop || Hyprland.new
      @reader = reader || ScreenText.new
      @entries = entries
      @launch = launch
      @sleeper = sleeper
      @out = out
      @err = err
      @input = input
    end

    def run(argv)
      options = { button: "left", count: 1 }
      command, *arguments = parser(options).permute(protect_negative(argv))
      return help(command) if options[:help] || [nil, "help"].include?(command)

      act(command, arguments, options)
      OK
    rescue OptionParser::ParseError, ArgumentError => e
      fail_with(USAGE, e.message)
    rescue Hyprland::Moved, TextClick::NotThere => e
      fail_with(STOPPED, e.message)
    rescue Error => e
      fail_with(UNAVAILABLE, e.message)
    ensure
      @reader.close
    end

    # The steps `Instant` made of a plain request.
    def steps(steps, argv)
      options = {}
      rest = parser(options).permute(argv)
      raise ArgumentError, "unexpected: #{rest.join(" ")}" if rest.any?

      plan = prepare(steps, options)
      number = 0
      plan.each { |step| perform(step, step["quiet"] ? number : number += 1) }
      picture(options[:shot])
      OK
    rescue OptionParser::ParseError, ArgumentError => e
      fail_with(USAGE, "#{e.message}; nothing was sent")
    rescue Hyprland::Moved, TextClick::NotThere => e
      @out.puts(number.to_i.zero? ? "STOPPED: #{e.message}; nothing was sent" : "step #{number} STOPPED: #{e.message}")
      STOPPED
    rescue Error => e
      fail_with(UNAVAILABLE, number.to_i.zero? ? "#{e.message}; nothing was sent" : "step #{number}: #{e.message}")
    ensure
      @reader.close
    end

    private

    # A scroll upwards, or a text such as -5, is not an option. Marked here, unmarked by `plain`.
    def protect_negative(argv)
      at = argv.index { %w[scroll type].include?(_1) } or return argv
      argv.each_with_index.map { |word, index| index > at ? word.sub(/\A-(?=\d)/, "\0-") : word }
    end

    def plain(word) = word.delete_prefix("\0")

    def parser(options)
      OptionParser.new do |parser|
        parser.on("--button NAME", WaylandPointer::BUTTONS.keys) { |v| options[:button] = v }
        parser.on("--count N", Integer) { |v| options[:count] = v }
        parser.on("--sideways") { options[:sideways] = true }
        parser.on("--app NAME") { |v| options[:app] = v }
        parser.on("--front") { options[:front] = true }
        parser.on("--window ADDRESS", "with --front: only while this window is in front") { |v| options[:window] = v }
        parser.on("--here") { nil }
        parser.on("--shot PATH") { |v| options[:shot] = v }
        parser.on("-h", "--help") { options[:help] = true }
      end
    end

    def help(command)
      @out.puts(HELP)
      command.nil? ? USAGE : OK
    end

    def fail_with(code, message)
      @err.puts(message)
      code
    end

    def act(command, arguments, options)
      wanted = { "windows" => [0], "screenshot" => [1], "key" => [1], "type" => [1], "click" => [2],
                 "click-text" => [1], "scroll" => [1, 3] }[command]
      raise ArgumentError, "unknown: wrangle here #{command}; see wrangle here --help" unless wanted
      unless wanted.include?(arguments.length)
        raise ArgumentError,
              "#{command} takes #{wanted.join(" or ")} argument(s)"
      end

      case command
      when "windows" then windows
      when "screenshot" then picture(File.expand_path(arguments.first))
      when "key" then @desktop.key(arguments.first)
      when "type" then @desktop.type(arguments.first == "-" ? @input.read : plain(arguments.first))
      when "click" then @desktop.click(*whole(arguments), button: options[:button], count: options[:count])
      when "click-text" then clicked(arguments.first, options)
      when "scroll" then scroll(*whole(arguments), sideways: options[:sideways] || false)
      end
    end

    def whole(words) = words.map { Integer(plain(_1), 10) }

    def scroll(notches, *point, sideways:)
      @desktop.scroll(notches, over: (point if point.any?), horizontal: sideways, back: point.empty?)
    end

    def clicked(name, options) = @out.puts("clicked #{name.inspect} at #{click_text(name, options)}")

    # options: button and count, as symbols from the command line or strings from a step. Where it clicked, as
    # pixels of the screenshot. The pointer stays where it clicked, so a dialog the click opened keeps the keyboard.
    def click_text(name, options)
      button = options[:button] || options["button"] || "left"
      count = options[:count] || options["count"] || 1
      spot = TextClick.new(desktop: @desktop, reader: @reader).click(name, button:, count:)
      @desktop.on_picture(*spot).join(",")
    end

    def windows
      front = @desktop.front&.fetch("address")
      @desktop.windows.sort_by { _1["focusHistoryID"] }.each do |window|
        mark = window["address"] == front ? "*" : " "
        words = [mark, window["pid"].to_s.ljust(7), window["class"].to_s.ljust(24), window["title"]]
        @out.puts("#{words.join(" ")}  on workspace #{window.dig("workspace", "name")}")
      end
    end

    def picture(path)
      return unless path

      @out.puts("shot #{@desktop.screenshot(path)}")
    end

    # Everything that can be wrong is found before anything is opened or sent.
    def prepare(steps, options)
      check_options(options)

      @reader.start! if steps.any? { _1["action"] == "click" }

      opens = steps.first["action"] == "open"
      raise ArgumentError, "say which app: --app NAME, or --front for the one in front" unless
        options[:app] || options[:front] || opens

      steps = [{ "action" => "open", "app" => options[:app], "quiet" => true }, *steps] if options[:app]
      steps = steps.map { |step| step["app"] ? step.merge("found" => app(step["app"])) : step }
      raise DriverUnavailable, "the screen is locked" if @desktop.locked?

      @desktop.pin(options[:window]) if options[:window]
      steps
    end

    def check_options(options)
      raise ArgumentError, "give --app or --front, not both" if options[:app] && options[:front]
      raise ArgumentError, "--window goes with --front" if options[:window] && !options[:front]
    end

    # An app that is running, or one that can be started.
    def app(name)
      entry = @entries.find(name)
      open = @desktop.windows.sort_by { _1["focusHistoryID"] }.find { |window| belongs?(window, name, entry) }
      raise ArgumentError, "there is no app named #{name.inspect}" unless entry || open

      { "entry" => entry, "window" => open }
    end

    def belongs?(window, name, entry)
      classes = [window["class"], window["initialClass"]].compact.map(&:downcase) - [""]
      wanted = [name, entry&.id, entry&.window_class].compact.map(&:downcase) - [""]
      wanted.intersect?(classes)
    end

    def perform(step, number)
      case step["action"]
      when "open" then open_up(step)
      when "key" then @desktop.key(step["key"])
      when "type" then @desktop.type(step["text"])
      when "wheel" then note = wheel(step)
      when "click" then note = " at #{click_text(step["says"], step)}"
      when "close" then note = ", but it is still open; it may be asking something" unless @desktop.close?
      end
      @out.puts("step #{number} #{describe(step)} ok#{note}") unless step["quiet"]
      @sleeper.call(step["wait"] || 0.2)
    end

    def describe(step)
      case step["action"]
      when "open" then "open #{step["app"] || step["url"]}"
      when "key" then "key #{step["key"].inspect}"
      when "type" then "type #{step["text"].length} characters"
      when "close" then "close the window"
      when "click" then "#{"double " if step["count"] == 2}#{"right " if step["button"]}click #{step["says"].inspect}"
      else "scroll #{step["to"]}"
      end
    end

    def open_up(step)
      window = step.dig("found", "window")
      return @desktop.focus(window) if window

      before = @desktop.windows.to_h { _1.values_at("address", "title") }
      before[:front] = @desktop.front&.fetch("address")
      entry = step.dig("found", "entry")
      entry ? @launch.call("gtk-launch", entry.id) : @launch.call("xdg-open", step["url"])
      @desktop.focus(opened_window(before, step))
    end

    # A new window. An address opens in the default browser, perhaps one that is there already, whose title
    # then changes (the one used last); no other app's window counts. Without a known browser, the front window
    # changes. A started app's own window comes first; one whose class names it nowhere is taken after a while.
    def opened_window(before, step)
      browser = (@desktop.default_browser if step["url"])
      entry = step["url"] ? browser && @entries.find(browser) : step.dig("found", "entry")
      polls = 0
      @desktop.wait_until("#{step["app"] || "the browser"} did not open a window", seconds: 15) do
        polls += 1
        next front_changed(before) if step["url"] && !browser
        next started_window(before, step, entry, polls) unless step["url"]

        windows = @desktop.windows.select { belongs?(_1, browser, entry) }
        windows.find { !before.key?(_1["address"]) } ||
          windows.reject { before[_1["address"]] == _1["title"] }.min_by { _1["focusHistoryID"] }
      end
    end

    def front_changed(before) = @desktop.front.then { _1 if _1 && _1["address"] != before[:front] }

    def started_window(before, step, entry, polls)
      fresh = @desktop.windows.reject { before.key?(_1["address"]) }
      fresh.find { belongs?(_1, step["app"], entry) } || (fresh.first if polls > 100)
    end

    def wheel(step)
      notches = ENDS.fetch(step["to"]) { ScrollPhrase.notches(step, NOTCHES) * (step["to"] == "up" ? -1 : 1) }
      before = @desktop.look
      @desktop.scroll(notches)
      @sleeper.call(0.3)
      ", but nothing moved" if Hyprland.same?(before, @desktop.look)
    end
  end
end
