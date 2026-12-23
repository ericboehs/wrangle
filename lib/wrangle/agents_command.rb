# frozen_string_literal: true

require "json"
require "optparse"

module Wrangle
  # `wrangle agents list|parse|ask`: the voice app's way to the user's named agent sessions, through pi-agent-link's
  # relay. `parse` reads a spoken request and lists the sessions only when it might name one; `ask` sends one
  # confirmed question and prints the answer, cleaned, for display and speech only.
  class AgentsCommand
    OK = 0
    FAILED = 1
    USAGE = 2
    UNAVAILABLE = 5
    LINES = 12
    CHARACTERS = 700

    HELP = <<~TEXT
      wrangle agents - ask your named pi sessions through pi-agent-link's relay

        wrangle agents list [--json]               the live sessions and whether each is busy
        wrangle agents parse TEXT                  what a spoken request means, as one JSON line
        wrangle agents ask --pid PID --name NAME [--timeout SECONDS] [--json] WORDS
                                                   send WORDS, as spoken by you, and print the answer

      The relay is WRANGLE_AGENT_LINK, else pi-agent-link-relay on PATH. Answers are only shown and spoken.
    TEXT

    def initialize(link: nil, out: $stdout, err: $stderr)
      @link = link || AgentLink.new
      @out = out
      @err = err
    end

    def run(argv)
      options = { seconds: AgentLink::ASK_SECONDS }
      command, *rest = parser(options).parse(argv)
      return help(options[:help] || command == "help") if options[:help] || command.nil? || command == "help"

      case command
      when "list" then list(options)
      when "parse" then parse(rest.join(" "))
      when "ask" then ask(rest.join(" "), options)
      else fail_with(USAGE, "unknown: wrangle agents #{command}; see wrangle agents --help")
      end
    rescue OptionParser::ParseError => e
      fail_with(USAGE, e.message)
    end

    # The JSON the voice app reads for a request: none, list, ask, or say (a problem, shown as it is).
    def interpret(text)
      return { "kind" => "none" } unless AgentAsk.candidate?(text)
      return say(*AgentLink::NOT_SET_UP.split("\n", 2)) if !@link.available? && AgentAsk.list?(text)
      return { "kind" => "none" } unless @link.available?

      sessions = @link.sessions
      names = { "names" => sessions.map { |row| row["name"] } }
      kind, *rest = AgentAsk.parse(text, sessions)
      return names.merge(unaddressed(text, sessions: sessions) || { "kind" => "none" }) if kind.nil?

      names.merge(planned(kind, rest, sessions))
    rescue AgentLink::Unavailable => e
      return say("The agents did not answer", e.message) if AgentAsk.list?(text)

      unaddressed(text, e.message) || { "kind" => "none" }
    end

    def self.listing(sessions)
      return "No agents are running." if sessions.empty?

      sessions.map { |row| "#{row["name"]} — #{status(row["status"])}" }.join("\n")
    end

    def self.status(status)
      case status.to_s
      when "idle" then "idle"
      when /\Atool:(.+)\z/ then "busy (#{Regexp.last_match(1)})"
      when "" then "unknown"
      else "busy (#{status})"
      end
    end

    private

    def planned(kind, rest, sessions)
      case kind
      when :list
        count = sessions.length
        { "kind" => "list", "heading" => "#{count} agent#{"s" unless count == 1}",
          "text" => self.class.listing(sessions) }
      when :broadcast then say("Ask one agent at a time", "Name it: “ask Builder …”\n#{self.class.listing(sessions)}")
      when :ask
        row, words = rest
        { "kind" => "ask", "pid" => row["pid"], "name" => row["name"], "words" => words }
      when :unclear then say(*rest.first.split("\n", 2))
      else { "kind" => "none" }
      end
    end

    # Words meant for a named agent that is not there never go on to `wrangle do` or its agent instead: when the
    # agent was named as one ("ask agent Zebra …"), the relay failed, or the name is a slip of a live one. Anything
    # else ("ask Google …", "tell Mom …") goes on as a plain request.
    def unaddressed(text, problem = nil, sessions: nil)
      name = AgentAsk.addressee(text)
      return unless name
      return unless problem || AgentNames.explicit?(text) || AgentNames.near?(name, sessions || [])

      say("No agent named #{name}", "Nothing was sent.#{" #{problem}" if problem}")
    end

    def say(heading, text = "") = { "kind" => "say", "heading" => heading, "text" => text.to_s }

    def parser(options)
      OptionParser.new do |parser|
        parser.on("--pid PID", Integer) { |v| options[:pid] = v }
        parser.on("--name NAME") { |v| options[:name] = v }
        parser.on("--timeout SECONDS", Integer) { |v| options[:seconds] = v.clamp(1, AgentLink::ASK_SECONDS) }
        parser.on("--json") { options[:json] = true }
        parser.on("-h", "--help") { options[:help] = true }
      end
    end

    def help(asked)
      @out.puts(HELP)
      asked ? OK : USAGE
    end

    def fail_with(code, message)
      @err.puts(message)
      code
    end

    def list(options)
      sessions = @link.sessions
      @out.puts(options[:json] ? JSON.generate(sessions) : self.class.listing(sessions))
      OK
    rescue AgentLink::Unavailable => e
      fail_with(UNAVAILABLE, e.message)
    end

    def parse(text)
      @out.puts(JSON.generate(interpret(text)))
      OK
    end

    def ask(words, options)
      answer = answered(words, options)
      @out.puts(options[:json] ? JSON.generate(answer) : [answer["heading"], answer["text"]].join("\n"))
      answer["kind"] == "reply" ? OK : FAILED
    rescue ArgumentError => e
      fail_with(USAGE, e.message)
    end

    # Sent only to the session with that pid and that name: one that has since ended, or been renamed, is not asked.
    def answered(words, options)
      pid = options[:pid]
      name = options[:name].to_s
      raise ArgumentError, "usage: wrangle agents ask --pid PID --name NAME WORDS" unless pid && !name.empty?
      raise ArgumentError, "nothing to ask" if words.strip.empty?

      row = @link.sessions.find { |session| session["pid"] == pid && session["name"] == name }
      return failed("#{name} is not running", "Nothing was sent.") unless row

      reply = @link.ask(pid, words, seconds: options[:seconds], name: name, session_id: row["sessionId"])
      replied(name, reply, options[:seconds])
    rescue AgentLink::Unavailable => e
      failed("Could not ask #{name}", e.message)
    end

    def replied(name, reply, seconds)
      unless reply
        return { "kind" => "timeout", "heading" => "No answer from #{name}",
                 "text" => "Nothing came back in #{seconds} second#{"s" unless seconds == 1}; " \
                           "it may still be working on it." }
      end

      reply = AgentLink.clean(reply)
      shown, cut = AgentLink.cut(reply.empty? ? "(an empty answer)" : reply, lines: LINES, characters: CHARACTERS)
      shown += "\n… (cut; the whole answer is in #{name})" if cut
      { "kind" => "reply", "heading" => "#{name} says", "text" => shown, "cut" => cut,
        "speak" => AgentLink.speakable(reply) }
    end

    def failed(heading, text) = { "kind" => "error", "heading" => heading, "text" => text }
  end
end
