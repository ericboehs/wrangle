# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "open3"
require "shellwords"

module Wrangle
  # Reads and acts on one app of a Linux desktop through AT-SPI, over ssh.
  #
  # Every request sends `linux/atspi_helper.py` to `python3 -` in the guest, so nothing is installed
  # there and no server is left behind. Only the word `python3 -` reaches a shell: the request, and any
  # text to set, travels on stdin, which also makes a two-hop `ssh a ssh b` work without quoting.
  #
  # A ref is an element's own D-Bus path in one running app. It keeps its number for as long as the
  # element lives, and an action refuses when the element is gone, renamed or a different one.
  class Atspi
    HELPER = File.expand_path("linux/atspi_helper.py", __dir__)
    MARKER = "WRANGLE-ATSPI "
    TIMEOUT = 40
    KEPT_REFS = 6000

    # The guest named what went wrong: stale (observe again), usage, or unavailable.
    class Refusal < Error
      attr_reader :kind

      def initialize(kind, message)
        super(message)
        @kind = kind
      end
    end

    def self.home = File.join(ENV["WRANGLE_HOME"] || File.join(Dir.home, ".wrangle"), "atspi")

    def initialize(ssh: ENV.fetch("WRANGLE_ATSPI_SSH", nil), label: "default", home: self.class.home,
                   timeout: TIMEOUT)
      raise ArgumentError, "a label is letters, digits, dots, dashes and underscores" unless
        label.match?(/\A[A-Za-z0-9_][A-Za-z0-9._-]*\z/)

      @ssh = Shellwords.split(ssh.to_s)
      @path = File.join(home, "#{label}.json")
      @timeout = timeout
      @vault = Secrets::Vault.new
    end

    def apps = redact(call("op" => "apps"))
    def enable = redact(call("op" => "enable"))
    def observe(app, all: false) = remember(call("op" => "observe", "app" => app, "all" => all))
    def press(ref) = act("press", ref)
    def set_text(ref, text) = act("set-text", ref, "text" => text)

    private

    def act(operation, ref, extra = {})
      state = load_state
      target = state["refs"].find { |_path, entry| entry["ref"] == ref }
      raise Refusal.new("stale", "no ref #{ref}; observe again") unless target

      path, entry = target
      request = { "op" => operation, "target" => { "path" => path, **entry.except("ref") } }
      request["looks"] = state["looks"] if operation == "press"
      remember(call(request.merge(state["app"].slice("pid", "bus"), extra)), state)
    end

    # Numbers every element that can be acted on, and keeps the numbers an earlier look gave.
    def remember(reply, state = load_state(missing: {}))
      app = reply.fetch("app")
      state = {} unless state["app"].to_h.slice("pid", "bus") == app.slice("pid", "bus")
      known = state.fetch("refs", {})
      refs, following = number(reply.fetch("nodes"), known, state.fetch("next", 1))
      # An action's reply leaves out closed menus, whose items an earlier look may have numbered. The
      # guest checks each element again before acting, so keeping a dead one costs only a refusal.
      refs = known.merge(refs).to_a.last(KEPT_REFS).to_h
      # Whatever differs from these at the next press, before it is made, changes by itself. A field
      # does not: its text is what someone typed.
      looks = reply["nodes"].reject { _1["editable"] }.to_h { [_1["path"], _1["look"]] }
      save_state("app" => app.slice("pid", "bus"), "refs" => refs, "next" => following, "looks" => looks)
      reply["changes"]&.each { |change| change["ref"] = refs.dig(change["path"], "ref") }
      redact(reply)
    end

    def number(nodes, known, following)
      refs = nodes.reject { _1["ops"].empty? }.to_h do |node|
        node["ref"] = known.dig(node["path"], "ref") || following
        following += 1 if node["ref"] == following
        [node["path"], node.slice("ref", "role", "name_sha", "place")]
      end
      [refs, following]
    end

    def redact(reply) = @vault.redact(reply)

    # Holds identities and digests only; nothing that was on the screen is written to disk.
    def save_state(state)
      FileUtils.mkdir_p(File.dirname(@path), mode: 0o700)
      staged = "#{@path}.#{Process.pid}"
      File.write(staged, JSON.generate(state), perm: 0o600)
      File.rename(staged, @path)
    end

    def load_state(missing: nil)
      JSON.parse(File.read(@path))
    rescue Errno::ENOENT, JSON::ParserError
      missing || raise(Refusal.new("stale", "nothing has been observed yet; run observe first"))
    end

    def call(request)
      raise DriverUnavailable, "set WRANGLE_ATSPI_SSH to the ssh command that reaches the guest" if @ssh.empty?

      output, errors, status = capture(script(request), acting: request.key?("target"))
      line = output.lines.reverse.find { |text| text.start_with?(MARKER) }
      unless line
        tail = [errors, output].join("\n").lines.map(&:strip).reject(&:empty?).last(3).join(" | ")
        raise DriverUnavailable, "the guest sent no reply (exit #{status&.exitstatus}): #{Secrets.scrub(tail)}"
      end
      reply = JSON.parse(line.delete_prefix(MARKER))
      raise Refusal.new(reply["kind"], redact(reply["error"])) if reply["error"]

      reply
    end

    # The request as a Python string literal: JSON escaped to ASCII, then quoted by JSON again.
    def script(request)
      "#{File.read(HELPER)}\nmain(#{JSON.generate(JSON.generate(request, ascii_only: true))})\n"
    end

    def capture(input, acting:)
      Open3.popen3(*@ssh, "python3", "-") do |stdin, stdout, stderr, process|
        readers = [stdout, stderr].map { |io| Thread.new { read_all(io) } }
        send_input(stdin, input)
        unless process.join(@timeout)
          Process.kill("TERM", process.pid)
          process.join(2)
          note = acting ? "; the action may have happened, so observe before trying again" : ""
          raise DriverTimeout, "the guest did not answer in #{@timeout} s#{note}"
        end
        [*readers.map { |reader| reader.value.dup.force_encoding("UTF-8").scrub }, process.value]
      end
    rescue SystemCallError => e
      raise DriverUnavailable, "cannot run #{@ssh.first}: #{e.message}"
    end

    # After a timeout the pipe is closed under its reader, and what it had read no longer matters.
    def read_all(io)
      io.read
    rescue IOError
      ""
    end

    # ssh that fails at once closes its end first; its own error message says more than EPIPE.
    def send_input(stdin, input)
      stdin.write(input)
    rescue Errno::EPIPE
      nil
    ensure
      stdin.close
    end
  end
end
