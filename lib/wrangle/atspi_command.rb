# frozen_string_literal: true

require "optparse"

module Wrangle
  # `wrangle atspi …`: parses the command line, prints the reply and picks the exit code.
  class AtspiCommand
    OK = 0
    UNCONFIRMED = 1
    USAGE = 2
    STALE = 3
    UNAVAILABLE = 5
    REFUSALS = { "stale" => STALE, "usage" => USAGE }.freeze

    LINES = 120
    CHANGES = 12
    # Roles worth printing for their words alone. Containers have names too, but only repeat these.
    WORDS = ["label", "static", "heading", "paragraph", "alert", "notification", "status bar", "list item",
             "page tab", "link", "table cell"].freeze
    # Listed even when their toolkit gives them no action (GTK4 check boxes, Chromium's text fields),
    # so a control that needs a real click or real keys is not mistaken for a missing one.
    CONTROLS = ["button", "push button", "toggle button", "check box", "radio button", "switch", "combo box",
                "entry", "text", "spin button", "slider"].freeze

    HELP = <<~TEXT
      wrangle atspi - read and act on one app of a Linux desktop through AT-SPI, over ssh

        wrangle atspi apps                       list apps, and windows that expose nothing
        wrangle atspi enable                     turn accessibility on in the guest's session
        wrangle atspi observe APP [--match RE] [--all]
                                                 number what can be acted on; APP is a pid, or part of an
                                                 app name, window class or title
        wrangle atspi press REF                  press it, then check that something changed
        wrangle atspi set-text REF TEXT          replace a field's text, then read it back (TEXT - is stdin)

      Options: --label NAME (default "default"), --ssh COMMAND, --json

      WRANGLE_ATSPI_SSH is the ssh command that reaches the guest, for example
      "ssh vm" or "ssh host ssh -p 2223 user@127.0.0.1".

      Exit codes: 0 done and confirmed, 1 done but not confirmed (look before trying again), 2 usage,
      3 stale (observe again), 5 unavailable.
    TEXT

    def self.run(argv, **) = new(**).run(argv)

    def initialize(out: $stdout, err: $stderr, input: $stdin)
      @out = out
      @err = err
      @input = input
    end

    def run(argv)
      options = { label: "default", ssh: ENV.fetch("WRANGLE_ATSPI_SSH", nil) }
      command, *arguments = parser(options).permute(argv)
      return help(command) if options[:help] || command.nil? || command == "help"

      execute(command, arguments, options)
    rescue OptionParser::ParseError, RegexpError, ArgumentError => e
      fail_with(USAGE, e.message)
    rescue Atspi::Refusal => e
      fail_with(REFUSALS.fetch(e.kind, UNAVAILABLE), e.message)
    rescue Error => e
      fail_with(UNAVAILABLE, e.message)
    end

    private

    def parser(options)
      OptionParser.new do |parser|
        parser.on("--match RE") { |v| options[:match] = Regexp.new(v, Regexp::IGNORECASE) }
        parser.on("--all") { options[:all] = true }
        parser.on("--json") { options[:json] = true }
        parser.on("--label NAME") { |v| options[:label] = v }
        parser.on("--ssh COMMAND") { |v| options[:ssh] = v }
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

    def execute(command, arguments, options)
      count = { "apps" => 0, "enable" => 0, "observe" => 1, "press" => 1, "set-text" => 2 }[command]
      raise ArgumentError, "unknown atspi command: #{command}" unless count
      raise ArgumentError, "#{command} takes #{count} argument(s); see wrangle atspi --help" unless
        arguments.length == count

      guest = Atspi.new(ssh: options[:ssh], label: options[:label])
      reply = case command
              when "apps" then guest.apps
              when "enable" then guest.enable
              when "observe" then guest.observe(arguments.first, all: options[:all] || false)
              when "press" then guest.press(ref(arguments.first))
              else guest.set_text(ref(arguments.first), text(arguments.last))
              end
      options[:json] ? @out.puts(JSON.pretty_generate(reply)) : print_reply(command, reply, options)
      reply.fetch("verdict", "confirmed") == "confirmed" ? OK : UNCONFIRMED
    end

    def ref(value) = Integer(value, 10, exception: false) || raise(ArgumentError, "a ref is a number: #{value}")
    def text(value) = value == "-" ? @input.read : value

    def print_reply(command, reply, options)
      case command
      when "apps" then print_apps(reply)
      when "enable" then @out.puts("accessibility is #{reply["enabled"] ? "on" : "still off"} in the guest")
      when "observe" then print_observation(reply, options)
      else print_outcome(reply)
      end
    end

    def print_apps(reply)
      @out.puts("accessibility #{reply["enabled"] ? "on" : "off (run: wrangle atspi enable)"}")
      reply["apps"].select { _1["children"].positive? }.each do |app|
        @out.puts("  #{app["pid"]}  #{app["name"]}  #{app["toolkit"]}#{places(app["windows"])}")
      end
      reply["silent"].each { |window| @out.puts("  #{window["pid"]}  exposes nothing#{places([window])}") }
    end

    def places(windows)
      windows.map { |w| "  #{w["class"]} #{w["title"].inspect} on workspace #{w["workspace"]}" }.join
    end

    def print_observation(reply, options)
      app = reply["app"]
      @out.puts("#{app["name"]} (pid #{app["pid"]}, #{app["toolkit"]})#{places(reply["windows"])}")
      lines = shown_lines(reply["nodes"])
      total = lines.length
      lines = lines.grep(options[:match]) if options[:match]
      kept = options[:all] ? lines : lines.first(LINES)
      refs = reply["nodes"].count { _1["ref"] }
      note = kept.length < total ? "; showing #{kept.length} of #{total} lines" : ""
      note += ", --match or --all for more" if kept.length < lines.length
      @out.puts("refs #{refs}#{note}", kept)
      print_notes(reply)
    end

    def print_notes(reply)
      reply["limits"].first(5).each { |limit| @out.puts("limit: #{limit}") }
      @out.puts("hint: #{reply["hint"]}") if reply["hint"]
    end

    # One line per control, and per piece of text that no control or line above already says.
    def shown_lines(nodes)
      controls = []
      last = nil
      nodes.filter_map do |node|
        controls.pop while controls.any? && controls.last["depth"] >= node["depth"]
        words = node["text"] || node["name"]
        repeated = words == last || controls.any? { |parent| parent["name"].include?(words) }
        controls << node if node["ref"]
        next unless control?(node) || (!repeated && wordy?(node))

        last = words
        line(node)
      end
    end

    def control?(node)
      node["ref"] || node["protected"] || (CONTROLS.include?(node["role"]) && !node["name"].empty?)
    end

    def wordy?(node) = node["text"] || (WORDS.include?(node["role"]) && !node["name"].empty?)

    def line(node)
      number = node["ref"] ? node["ref"].to_s.rjust(4) : "    "
      parts = [number, node["role"], (node["name"].inspect unless node["name"].empty?)]
      parts << "= #{node["text"].inspect}" if node["text"]
      parts << "[#{node["states"].join(", ")}]" if node["states"].any?
      parts << "(protected: not read)" if node["protected"]
      parts << "(#{node["ops"].join(", ")})" if node["ops"].any?
      parts << "(no AT-SPI action; use VNC)" if inert?(node)
      parts.compact.join("  ")
    end

    def inert?(node)
      CONTROLS.include?(node["role"]) && node["ops"].empty? && !node["protected"] &&
        !node["states"].include?("disabled")
    end

    def print_outcome(reply)
      confirmed = reply["verdict"] == "confirmed"
      @out.puts("#{confirmed ? "confirmed" : "NOT CONFIRMED"}: #{reply["detail"]}")
      @out.puts("It may still have worked. Look before doing it again.") unless confirmed
      changes = reply["changes"]
      changes.first(CHANGES).each { |change| @out.puts(change_line(change)) }
      @out.puts("  … and #{changes.length - CHANGES} more changes") if changes.length > CHANGES
      refs = reply["nodes"].count { _1["ref"] }
      @out.puts("refs #{refs} now; elements keep their numbers (observe lists them)")
      print_notes(reply)
    end

    def change_line(change)
      number = change["ref"] ? "#{change["ref"]} " : ""
      "  #{change["kind"]}: #{number}#{change["role"]} #{[change["from"], change["to"]].compact.join(" -> ")}" \
        "#{" (changes by itself)" if change["restless"]}"
    end
  end
end
