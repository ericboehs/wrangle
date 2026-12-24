# frozen_string_literal: true

require "json"
require "open3"
require_relative "errors"

module Wrangle
  # A client for pi-agent-link's relay (`pi-agent-link-relay list|ask`, one JSON object on stdin, one on stdout), so
  # someone can ask their named coding-agent sessions something by voice. Wrangle does not depend on pi: without the
  # relay, agents are simply not set up. What an agent answers is untrusted text, for display and speech only.
  class AgentLink
    class Unavailable < Error; end

    RELAY = "pi-agent-link-relay"
    # Where the author keeps it; used only when it exists.
    FALLBACK = "~/Code/github.com/ericboehs/pi-boehsline/packages/agent-link/bin/pi-agent-link-relay"
    # The relay wants "name@host", and refuses this host's own name.
    FROM = "Wrangle Voice@voice"
    ASK_SECONDS = 120
    LIST_SECONDS = 15
    NOT_SET_UP = "Agents are not set up\nInstall pi-agent-link's relay (pi-agent-link-relay on PATH) " \
                 "or set WRANGLE_AGENT_LINK to it."
    HIDDEN = /[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\p{Co}\p{Cn}]/
    ESCAPES = %r{\e\[[0-?]*[ -/]*[@-~]|\e\][^\a\e]*(?:\a|\e\\)?|\e[@-_]}

    # Not Wrangle's own, so from the voice app it runs without the app's permissions (Sealed.outside).
    # The relay itself: WRANGLE_AGENT_LINK, else pi-agent-link-relay on PATH, else the author's checkout.
    def self.locate(env: ENV, fallback: File.expand_path(FALLBACK))
      chosen = env["WRANGLE_AGENT_LINK"].to_s
      return chosen if !chosen.empty? && File.executable?(chosen)

      found = env["PATH"].to_s.split(File::PATH_SEPARATOR).map { |dir| File.join(dir, RELAY) }
                         .find { |path| File.file?(path) && File.executable?(path) }
      found || (fallback if File.file?(fallback) && File.executable?(fallback))
    end

    # The words as the agent receives them: who said them, and that speech recognition may have got them wrong.
    def self.envelope(words)
      "[Spoken aloud by the owner of this Mac and sent by Wrangle Voice. The words are what speech recognition " \
        "heard and may be wrong. Answer in plain text; your first sentence or two are read aloud.]\n\n#{words}"
    end

    # Shown and spoken only: no control, bidi, zero-width or terminal escape sequences, and no runs of blank lines.
    def self.clean(text)
      text = text.to_s.dup.force_encoding(Encoding::UTF_8).scrub("�")
      text = text.gsub(ESCAPES, "").gsub(/\r\n?/, "\n").gsub("\t", "  ")
      text = text.gsub(/(?!\n)#{HIDDEN}/o, "").gsub(/(\p{M}{2})\p{M}+/, '\1')
      text.gsub(/[ \u00A0]+$/, "").gsub(/\n{3,}/, "\n\n").strip
    end

    # At most `lines` lines and `characters` characters, and whether anything was cut.
    def self.cut(text, lines: 12, characters: 700)
      kept = text.lines.first(lines).join.rstrip
      kept = kept[0, characters].rstrip if kept.length > characters
      [kept, kept.length < text.length]
    end

    # The first sentence or two, without markdown, links or code: what the system voice reads aloud.
    def self.speakable(text, most: 240)
      plain = clean(text).gsub(/```.*?(?:```|\z)/m, " ").gsub(/`([^`]*)`/, '\1').gsub(/\[([^\]]*)\]\([^)]*\)/, '\1')
                         .gsub(%r{https?://\S+}, "a link").gsub(/[*_#>|~]+/, " ").gsub(/\s+/, " ").strip
      sentences = plain.split(/(?<=[.!?])\s+/).map(&:strip).reject(&:empty?)
      spoken = sentences.first(2).join(" ")
      spoken = sentences.first.to_s if spoken.length > most
      spoken.length > most ? "#{spoken[0, most].sub(/\s+\S*\z/, "")} …" : spoken
    end

    # The runner takes the verb, the JSON argument and seconds, and returns the relay's parsed answer.
    def initialize(relay: self.class.locate, runner: nil)
      @relay = relay
      @runner = runner || method(:spawn)
    end

    def available? = !@relay.nil?

    # Named top-level sessions only: a subagent or a one-shot print run is not someone to talk to.
    def sessions
      answer = call("list", {}, LIST_SECONDS)
      Array(answer["sessions"]).filter_map do |row|
        next unless row.is_a?(Hash) && !row["subagent"] && !row["printMode"]

        name = self.class.clean(row["name"]).tr("\n", " ")
        next if name.empty?

        id = row["sessionId"].is_a?(String) && !row["sessionId"].empty? ? row["sessionId"] : nil
        { "name" => name, "pid" => row["pid"], "status" => self.class.clean(row["status"]),
          "sessionId" => id }.compact
      end
    end

    # The answer, cleaned, or nil when it did not come in time. The session id addresses it when the list gave one
    # (the relay tries it before anything else), else the pid: never a name, which may be shared. With a name, an
    # answer from any other session is refused: a pid that ended just before is read by the relay as a name prefix.
    def ask(pid, words, seconds: ASK_SECONDS, name: nil, session_id: nil)
      to = session_id.to_s.empty? ? pid.to_s : session_id.to_s
      answer = call("ask", { "to" => to, "message" => self.class.envelope(words), "from" => FROM,
                             "timeoutMs" => seconds * 1000 }, seconds + 15)
      answered = self.class.clean(answer["to"]).tr("\n", " ")
      if name && answered != name
        raise Unavailable, "the relay reached #{answered.empty? ? "an unnamed session" : answered}, not #{name}"
      end
      return nil if answer["timedOut"]

      self.class.clean(answer["reply"])
    end

    private

    def call(verb, args, seconds)
      raise Unavailable, NOT_SET_UP.tr("\n", ": ") unless @relay

      answer = @runner.call(verb, args, seconds)
      raise Unavailable, "the agent link did not answer" unless answer.is_a?(Hash)
      raise Unavailable, self.class.clean(answer["error"] || "the agent link failed") unless answer["ok"]

      answer
    end

    # Its stdin stays open until it answers: the relay stops at once, without answering, when stdin closes.
    def spawn(verb, args, seconds)
      env, command, options = Sealed.outside(@relay, verb)
      Open3.popen3(env, *command, **options) do |input, output, _errors, thread|
        input.write(JSON.generate(args))
        input.flush
        line = read_line(output, seconds)
        input.close
        stop(thread) unless line
        line && JSON.parse(line)
      end
    rescue SystemCallError, JSON::ParserError => e
      raise Unavailable, "the agent link failed: #{e.message}"
    end

    def read_line(output, seconds)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
      buffer = +""
      until buffer.include?("\n")
        left = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
        return nil unless left.positive? && output.wait_readable(left)

        chunk = output.read_nonblock(65_536, exception: false)
        return (buffer.empty? ? nil : buffer) if chunk.nil?

        buffer << chunk unless chunk == :wait_readable
      end
      buffer.lines.first
    end

    def stop(thread)
      Process.kill("TERM", thread.pid)
    rescue SystemCallError
      nil
    end
  end
end
