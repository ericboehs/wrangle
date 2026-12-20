# frozen_string_literal: true

require "digest/sha1"
require "fileutils"
require "json"
require "monitor"
require "securerandom"
require "socket"

require_relative "errors"

module Wrangle
  # The wire the CDP bridge speaks: an HTTP request/response loop, a minimal RFC 6455 client, and the
  # JSON messages Chrome sends over it. Half of it is a socket reader rather than a browser client,
  # because the interesting failures here are a socket that stops talking and a frame that arrives in
  # pieces.
  module Cdp
    MAX_MESSAGE = 32 * 1024 * 1024
    MAX_BODY = 8 * 1024 * 1024
    # The head of an HTTP response and of a WebSocket handshake are a few hundred bytes. Anything
    # far past that is an endpoint that will never finish the sentence, so the cap is what keeps a
    # broken peer from growing the buffer for the whole deadline.
    MAX_HEAD = 64 * 1024

    def self.now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    # Wait for a socket to be ready, or give up when the deadline says so. Every wait in this file
    # goes through one of these, so "a stopped endpoint cannot hold a session" is one rule in one
    # place rather than a promise each call site has to keep.
    def self.await(read, write, deadline)
      remaining = deadline - now
      raise BridgeTimeout, "The Chrome DevTools endpoint did not answer in time" if remaining <= 0
      return if IO.select(read, write, nil, remaining)

      raise BridgeTimeout, "The Chrome DevTools endpoint did not answer in time"
    end

    # A write against a peer that stopped reading fills the kernel buffer and then waits, so it is
    # written the same way it is read: until the socket refuses, and never past the deadline.
    def self.write_all(socket, data, deadline)
      bytes = data.to_s.b
      written = 0
      while written < bytes.bytesize
        case (sent = socket.write_nonblock(bytes.byteslice(written, bytes.bytesize - written), exception: false))
        when :wait_writable then await(nil, [socket], deadline)
        when :wait_readable then await([socket], nil, deadline)
        else written += sent
        end
      end
      written
    rescue IOError, SystemCallError => e
      raise BridgeError, "The Chrome DevTools connection failed: #{e.message}"
    end

    # Where the DevTools HTTP endpoint is. Botsun forwards a VM's Chromium onto a 0600 Unix socket, so
    # the socket is the case worth naming; host:port is for a Chromium started by hand.
    class Endpoint
      def self.parse(value)
        text = value.to_s.strip.delete_prefix("http://").delete_prefix("https://")
        raise ArgumentError, "A CDP endpoint is required: a Unix socket path or host:port" if text.empty?

        pattern = %r{\A([^:/]+):(\d+)\z}
        if text.start_with?("/")
          [:unix, text, nil]
        elsif (match = pattern.match(text))
          [:tcp, match[1], Integer(match[2])]
        elsif text.include?("/")
          [:unix, File.expand_path(text), nil]
        else
          raise ArgumentError, "#{value.inspect} is not a CDP endpoint: give a Unix socket path or host:port"
        end
      end

      def initialize(value)
        @kind, @place, @port = self.class.parse(value)
      end

      CONNECT_TIMEOUT = 10

      def to_s = @kind == :unix ? @place : "#{@place}:#{@port}"

      def open(timeout = CONNECT_TIMEOUT)
        deadline = Cdp.now + timeout
        socket = @kind == :unix ? unix_socket(deadline) : tcp_socket(deadline)
        socket.sync = true
        socket
      rescue SystemCallError, IOError => e
        raise BridgeError, "Could not reach the Chrome DevTools endpoint at #{self}: #{e.message}"
      end

      private

      # A connect is a wait like any other, so it gets the same deadline. Socket.tcp takes one for
      # a host:port; a Unix socket has no such argument, so its non-blocking connect is selected on
      # here rather than left to the kernel's own patience.
      def tcp_socket(deadline)
        Socket.tcp(@place, @port, connect_timeout: remaining(deadline), resolv_timeout: remaining(deadline))
      rescue Errno::ETIMEDOUT, IO::TimeoutError
        raise BridgeTimeout, "The Chrome DevTools endpoint at #{self} did not accept a connection in time"
      end

      def unix_socket(deadline)
        socket = Socket.new(Socket::AF_UNIX, Socket::SOCK_STREAM, 0)
        return socket unless socket.connect_nonblock(Socket.pack_sockaddr_un(@place), exception: false).is_a?(Symbol)

        begin
          Cdp.await([socket], [socket], deadline)
          error = socket.getsockopt(Socket::SOL_SOCKET, Socket::SO_ERROR).int
          raise SystemCallError.new("connect(2) for #{@place}", error) unless error.zero?
        rescue StandardError
          socket.close # a failed or timed-out connect never leaks its descriptor
          raise
        end
        socket
      end

      def remaining(deadline)
        left = deadline - Cdp.now
        raise BridgeTimeout, "The Chrome DevTools endpoint at #{self} did not accept a connection in time" if
          left <= 0

        left
      end
    end

    # A deadline-bound reader. Every read here can wait on a browser that has stopped answering, so
    # each one is given the moment it must give up rather than being trusted to return.
    class Reader
      def initialize(socket)
        @socket = socket
        @buffer = +"".b
        @at_eof = false
      end

      # A head that never ends is not a response, and waiting out the deadline for it is how a
      # buffer becomes the failure. The token is looked for after the cap so a head that landed
      # exactly on it is still read.
      def read_until(token, deadline, limit: MAX_HEAD)
        token = token.b
        loop do
          found = @buffer.index(token)
          return take(found + token.bytesize) if found
          if @buffer.bytesize > limit
            raise BridgeError, "The Chrome DevTools response sent #{@buffer.bytesize} bytes without #{token.inspect}"
          end

          read_more(deadline)
        end
      end

      def read_bytes(count, deadline)
        read_more(deadline) while @buffer.bytesize < count
        take(count)
      end

      def read_to_eof(deadline)
        loop do
          return take(@buffer.bytesize) if @at_eof
          raise BridgeError, "The Chrome DevTools response was larger than #{MAX_BODY} bytes" if
            @buffer.bytesize > MAX_BODY

          read_more(deadline)
        end
      end

      private

      def take(count)
        chunk = @buffer.byteslice(0, count)
        @buffer = @buffer.byteslice(count, @buffer.bytesize - count) || +"".b
        chunk
      end

      def read_more(deadline)
        closed! if @at_eof

        case (chunk = @socket.read_nonblock(16_384, exception: false))
        when :wait_readable then Cdp.await([@socket], nil, deadline)
        when :wait_writable then Cdp.await(nil, [@socket], deadline)
        when nil then @at_eof = true
        else @buffer << chunk
        end
      rescue IOError, SystemCallError => e
        raise BridgeError, "The Chrome DevTools connection failed: #{e.message}"
      end

      def closed!
        raise BridgeError, "The Chrome DevTools endpoint closed the connection"
      end
    end

    # One request per connection, which is what the DevTools HTTP server does anyway.
    class Http
      Reply = Struct.new(:status, :body)
      HEAD = "Host: localhost\r\nAccept: application/json\r\nConnection: close\r\n"

      def initialize(endpoint, timeout: 10)
        @endpoint = endpoint
        @timeout = timeout
      end

      def get(path) = request("GET", path)
      def put(path) = request("PUT", path)

      def request(method, path)
        deadline = Cdp.now + @timeout
        socket = @endpoint.open(@timeout)
        reader = Reader.new(socket)
        Cdp.write_all(socket, "#{method} #{path} HTTP/1.1\r\n#{HEAD}\r\n", deadline)
        status, headers = read_head(reader, deadline)
        Reply.new(status, read_body(reader, headers, deadline))
      ensure
        socket&.close
      end

      private

      def read_head(reader, deadline)
        lines = reader.read_until("\r\n\r\n", deadline).split("\r\n")
        status = lines.first.to_s.split[1].to_i
        raise BridgeError, "The DevTools endpoint sent no HTTP status" if status.zero?

        [status, headers(lines.drop(1))]
      end

      def headers(lines)
        lines.each_with_object({}) do |line, found|
          name, value = line.split(":", 2)
          found[name.to_s.downcase] = value.to_s.strip if value
        end
      end

      def read_body(reader, headers, deadline)
        if headers["transfer-encoding"].to_s.downcase.include?("chunked")
          read_chunked(reader, deadline)
        elsif (length = headers["content-length"].to_i).positive?
          raise BridgeError, "The Chrome DevTools response announced more than #{MAX_BODY} bytes" if length > MAX_BODY

          reader.read_bytes(length, deadline)
        else
          reader.read_to_eof(deadline)
        end
      end

      # A chunk size is the endpoint's number, not ours, so it is checked before it is allocated;
      # and the chunks add up, so the total is checked as they arrive.
      def read_chunked(reader, deadline)
        body = +"".b
        loop do
          size = reader.read_until("\r\n", deadline).to_i(16)
          break if size <= 0
          raise BridgeError, "The Chrome DevTools response announced a #{size}-byte chunk" if size > MAX_BODY
          raise BridgeError, "The Chrome DevTools response was larger than #{MAX_BODY} bytes" if
            body.bytesize + size > MAX_BODY

          body << reader.read_bytes(size, deadline)
          reader.read_bytes(2, deadline)
        end
        body
      end
    end

    # The smallest client that can hold a CDP conversation: masked frames out, fragmented messages and
    # keepalive pings in, and a cap on how much one message may become.
    class WebSocket
      GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
      TEXT = 0x1
      BINARY = 0x2
      CLOSE = 0x8
      PING = 0x9
      PONG = 0xA
      CONTINUATION = 0x0

      def self.connect(endpoint, path, timeout)
        deadline = Cdp.now + timeout
        socket = endpoint.open(timeout)
        begin
          key = [SecureRandom.random_bytes(16)].pack("m0")
          Cdp.write_all(socket, "GET #{path} HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\n" \
                                "Connection: Upgrade\r\nSec-WebSocket-Key: #{key}\r\n" \
                                "Sec-WebSocket-Version: 13\r\n\r\n", deadline)
          reader = Reader.new(socket)
          verify(reader.read_until("\r\n\r\n", deadline), key)
          new(socket, reader, timeout: timeout)
        rescue StandardError
          begin
            socket.close
          rescue StandardError
            nil
          end
          raise
        end
      end

      # A handshake is three promises, and all three are checked: it upgraded, it upgraded *this*
      # connection, and the accept key is the one this key earns.
      def self.verify(head, key)
        lines = head.split("\r\n")
        status = lines.first.to_s.split[1].to_i
        raise BridgeError, "The DevTools WebSocket refused the upgrade (HTTP #{status})" unless status == 101

        headers = handshake_headers(lines.drop(1))
        unless headers["upgrade"].to_s.casecmp?("websocket") &&
               headers["connection"].to_s.downcase.include?("upgrade")
          raise BridgeError, "The DevTools WebSocket answered without upgrading the connection"
        end

        expected = [Digest::SHA1.digest(key + GUID)].pack("m0")
        raise BridgeError, "The DevTools WebSocket answered with the wrong accept key" unless
          headers["sec-websocket-accept"] == expected
      end

      def self.handshake_headers(lines)
        lines.each_with_object({}) do |line, found|
          name, value = line.split(":", 2)
          found[name.to_s.downcase] = value.to_s.strip if value
        end
      end

      def self.mask(payload, key)
        payload.bytes.each_with_index.map { |byte, index| byte ^ key.getbyte(index % 4) }.pack("C*")
      end

      def initialize(socket, reader, timeout: 10)
        @socket = socket
        @reader = reader
        @timeout = timeout
      end

      def alive? = !@socket.closed?

      def write_text(text, deadline = nil) = write_frame(TEXT, text, deadline)

      def close
        write_frame(CLOSE, +"".b, Cdp.now + 1)
        @socket.close unless @socket.closed?
      rescue StandardError
        nil
      end

      # Messages are reassembled from fragments, pings are answered as they arrive, and a close frame
      # is acknowledged before it is reported, because the other end is entitled to that reply.
      def read_message(deadline)
        message = +"".b
        loop do
          fin, opcode, payload = read_frame(deadline)
          case opcode
          when PING then write_frame(PONG, payload)
          when PONG then nil
          when CLOSE then hang_up(payload)
          when TEXT, BINARY, CONTINUATION
            append(message, payload)
            return message if fin
          else raise BridgeError, "The DevTools WebSocket sent opcode #{opcode}"
          end
        end
      end

      private

      def append(message, payload)
        message << payload
        raise BridgeError, "The DevTools WebSocket sent a message over #{MAX_MESSAGE} bytes" if
          message.bytesize > MAX_MESSAGE
      end

      def hang_up(payload)
        close
        note = payload.empty? ? "" : " (#{payload.byteslice(0, 100)})"
        raise BridgeError, "The DevTools WebSocket closed#{note}"
      end

      # A server frame is unmasked, unfragmented if it is control, and never sets a reserved bit.
      # Those are the client's obligations in RFC 6455, and a peer that breaks them is not a peer to
      # keep reading.
      def read_frame(deadline)
        first, second = @reader.read_bytes(2, deadline).bytes
        raise BridgeError, "The DevTools WebSocket sent a masked frame" if second.anybits?(0x80)
        raise BridgeError, "The DevTools WebSocket sent a frame with reserved bits set" if first.anybits?(0x70)

        fin = first.anybits?(0x80)
        opcode = first & 0x0F
        length = second & 0x7F
        if opcode >= CLOSE
          raise BridgeError, "The DevTools WebSocket sent a fragmented control frame" unless fin
          raise BridgeError, "The DevTools WebSocket sent a control frame over 125 bytes" if length > 125
        end
        length = @reader.read_bytes(2, deadline).unpack1("n") if length == 126
        length = @reader.read_bytes(8, deadline).unpack1("Q>") if length == 127
        raise BridgeError, "The DevTools WebSocket sent a frame over #{MAX_MESSAGE} bytes" if length > MAX_MESSAGE

        payload = length.zero? ? +"".b : @reader.read_bytes(length, deadline)
        [fin, opcode, payload]
      end

      def write_frame(opcode, payload, deadline = nil)
        data = payload.to_s.b
        mask = SecureRandom.random_bytes(4)
        Cdp.write_all(@socket, header(opcode, data.bytesize, mask) + WebSocket.mask(data, mask),
                      deadline || (Cdp.now + @timeout))
      end

      def header(opcode, length, mask)
        bytes = [0x80 | opcode]
        if length < 126
          bytes << (0x80 | length)
        elsif length < 65_536
          bytes << (0x80 | 126)
          bytes.concat([length].pack("n").bytes)
        else
          bytes << (0x80 | 127)
          bytes.concat([length].pack("Q>").bytes)
        end
        bytes.concat(mask.bytes).pack("C*")
      end
    end

    # The CDP message layer: one command out, one reply matched by id, and anything else on the wire
    # is not this command's answer.
    class Connection
      def initialize(socket)
        @socket = socket
        @next_id = 1
      end

      def alive? = @socket.alive?

      def close = @socket.close

      def command(method, params = {}, timeout: 10)
        id = @next_id
        @next_id += 1
        deadline = Cdp.now + timeout
        @socket.write_text(JSON.generate(id: id, method: method, params: params), deadline)
        receive(id, method, deadline)
      end

      private

      def receive(id, method, deadline)
        loop do
          message = decode(@socket.read_message(deadline))
          next unless message.is_a?(Hash)
          next unless message["id"] == id

          error = message["error"]
          raise BridgeCallError.new("cdp_error", "#{method} failed: #{error["message"]}") if error.is_a?(Hash)

          return message["result"].is_a?(Hash) ? message["result"] : {}
        end
      end

      # An event or a malformed line is not an answer to anything; it is stepped over.
      def decode(text)
        JSON.parse(text)
      rescue JSON::ParserError
        nil
      end
    end
  end

  # Drives an isolated Chromium through the Chrome DevTools Protocol.
  #
  # The page protocol is unchanged: the same `snapshot.js` and `page.js`, the same request JSON, the
  # same document epoch. What changes is the pipe — `Runtime.evaluate` where Apple Events used to be —
  # so this is a transport swap like the MCP bridge, not a second implementation of observation or
  # action.
  #
  # A CDP "window" is a page target. That is the whole mapping, and it is the reason placement options
  # are refused here: a target has no geometry to place.
  class CdpBridge
    SCRIPTS = File.expand_path("js", __dir__)
    MISSING = "__wrangle_runtime_missing__"
    # Ops that only read. A mutation is never re-dispatched, so only these may be retried after the
    # page runtime is reinstalled.
    READ_ONLY = %w[install observe marker guard probe read].freeze
    MAX_RESULT = 4_000_000
    LOAD_TIMEOUT = 15
    # A new target is about:blank, which is already 'complete'. Waiting on readiness alone therefore
    # returns the blank document whenever the real page is slower than the first poll.
    READY = "document.readyState === 'complete' && location.href !== 'about:blank' ? location.href : null"

    def initialize(endpoint: nil, request_timeout: 30, startup_timeout: 10)
      @endpoint = Cdp::Endpoint.new(endpoint)
      @http = Cdp::Http.new(@endpoint, timeout: request_timeout)
      @request_timeout = request_timeout
      @startup_timeout = startup_timeout
      @lock = Monitor.new
      @connections = {}
      @opened = []
      @started = false
      @closed = false
      @browser = nil
    end

    def endpoint = @endpoint.to_s

    # A CDP window is a page target, and a target names itself with an opaque string.
    def window_ids_are_strings? = true

    def running? = !@closed

    # Confirm something is listening and that it says it is Chromium. The DevTools endpoint is
    # stateless, so there is no process to keep alive afterwards — only page connections.
    def start
      @lock.synchronize do
        return 1 if @started

        version = json(@http.get("/json/version"), "DevTools version")
        raise BridgeError, "The DevTools endpoint did not describe its browser" unless version.is_a?(Hash)

        @browser = version["Browser"]
        @started = true
        1
      end
    end

    def request(op, timeout: nil, **params)
      @lock.synchronize do
        ensure_open
        start unless @started
        case op.to_s
        when "ping" then { "ok" => true, "browser" => @browser }
        when "windows" then { "windows" => page_targets(titles: params[:titles]) }
        when "open" then open_target(params, timeout)
        when "attach" then attach_target(params)
        when "close" then close_target(params)
        when "displays", "bounds"
          raise BridgeCallError.new("unsupported", "The CDP backend has no window geometry; drop " \
                                                   "--display/--side, or use the Apple Events backend.")
        else
          raise BridgeCallError.new("unsupported", "The CDP backend does not support #{op.inspect}")
        end
      end
    end

    # Run one code-owned page request in the scoped target and decode its JSON reply, exactly as the
    # Apple Events bridge does. `verify` is unnecessary here: the protocol reply is itself the
    # acknowledgement, so a request that returns at all was delivered.
    def evaluate(scope, page_request, verify: false, timeout: nil) # rubocop:disable Lint/UnusedMethodArgument
      raise ArgumentError, "Bridge evaluation needs a scope and a request" unless scope.is_a?(Hash) &&
                                                                                  page_request.is_a?(Hash)

      @lock.synchronize do
        ensure_open
        start
        target = verify_scope(scope)
        originate(target["id"], page_request, timeout)
      end
    end

    # The target renders its own PNG; nothing outside the page is captured.
    def screenshot(scope, path)
      @lock.synchronize do
        ensure_open
        start
        target = verify_scope(scope)
        shot = with_connection(target["id"]) do |connection|
          connection.command("Page.captureScreenshot", { "format" => "png" })
        end
        data = shot["data"]
        raise BridgeError, "The DevTools endpoint returned no screenshot" unless data.is_a?(String) && !data.empty?

        FileUtils.mkdir_p(File.dirname(path))
        File.binwrite(path, data.unpack1("m"))
        { "path" => path, "frame" => "viewport" }
      end
    end

    def close
      @lock.synchronize do
        return if @closed

        @closed = true
        @connections.each_key { |id| disconnect(id) }
      end
    end

    private

    def ensure_open
      raise BridgeError, "The CDP bridge is closed" if @closed
    end

    def now = Cdp.now

    # The scope check said the target was there; a CDP error may only mean it died in between. That
    # is a lost scope, not a protocol failure, so it is reported as the same thing a vanished window
    # is — but only after asking, because any other CDP error is the page's own business.
    def originate(id, page_request, timeout)
      decode(dispatch(id, page_request, timeout))
    rescue BridgeCallError => e
      raise unless e.code == "cdp_error" && gone?(id)

      raise BridgeCallError.new("window_gone", "The CDP target #{id} no longer exists")
    end

    def gone?(id)
      targets.none? { |candidate| candidate["id"] == id }
    rescue BridgeError, IOError, SystemCallError
      false
    end

    def targets
      listed = json(@http.get("/json/list"), "target list")
      raise BridgeError, "The DevTools endpoint did not return a list of targets" unless listed.is_a?(Array)

      listed.select { |target| target.is_a?(Hash) && target["type"] == "page" }
    end

    def page_targets(titles: false)
      targets.map do |target|
        described = { "window_id" => target["id"], "tabs" => 1, "tab_index" => 1,
                      "display" => nil, "bounds" => nil }
        # Titles and URLs identify a tab to its owner, so they are opt-in and never implied.
        titles ? described.merge("url" => target["url"].to_s, "title" => target["title"].to_s) : described
      end
    end

    # A scope is a target that still exists, and — when the session was handed one — still shows the
    # page it was handed.
    def verify_scope(scope)
      id = (scope["window_id"] || scope[:window_id]).to_s
      target = targets.find { |candidate| candidate["id"] == id }
      raise BridgeCallError.new("window_gone", "The CDP target #{id} no longer exists") unless target

      wanted = scope["url"] || scope[:url]
      if wanted.is_a?(String) && !wanted.empty? && target["url"] != wanted
        raise BridgeCallError.new("scope_changed", "The scoped CDP tab is showing a different page")
      end

      target
    end

    def open_target(params, timeout)
      url = params[:url] || params["url"]
      raise BridgeCallError.new("usage", "The CDP backend needs a URL to open") unless url.is_a?(String) &&
                                                                                       !url.empty?
      if params[:display] || params[:bounds]
        raise BridgeCallError.new("unsupported", "The CDP backend places no window and cannot honour " \
                                                 "--display; drop the placement options.")
      end

      id = create_target
      @opened << id
      begin
        navigate(id, url, load_wait(params), timeout)
      rescue StandardError
        # No session learns this target's id until open returns, so nothing else could close it.
        discard(id)
        raise
      end
      { "window_id" => id, "tab_index" => 1, "url" => current_url(id) || url, "bounds" => nil }
    end

    def create_target
      reply = @http.put("/json/new?about:blank")
      raise BridgeError, "Chrome refused to open a target (HTTP #{reply.status})" unless reply.status.between?(200, 299)

      created = parse(reply.body, "new target")
      id = created.is_a?(Hash) ? created["id"].to_s : ""
      raise BridgeError, "Chrome created no target" if id.empty?

      id
    end

    def navigate(id, url, load, timeout)
      delay = timeout.is_a?(Numeric) && timeout.positive? ? timeout : @startup_timeout
      with_connection(id) do |connection|
        connection.command("Page.enable", {}, timeout: delay)
        result = connection.command("Page.navigate", { "url" => url }, timeout: delay)
        refusal = result["errorText"]
        raise BridgeCallError.new("open_failed", "Chrome could not open #{url}: #{refusal}") if
          refusal.is_a?(String) && !refusal.empty?
      end
      await_load(id, load)
    end

    def await_load(id, timeout)
      deadline = now + timeout
      loop do
        left = deadline - now
        return false if left <= 0

        ready = evaluate_or_nil(id, READY, left)
        return false if ready.nil?
        return true if ready.dig("result", "value")

        sleep(0.05)
      end
    end

    # A page that stopped answering mid-frame leaves the connection half-read. The timeout is a
    # `with_connection` failure like any other, so the connection is dropped here rather than kept
    # for the next call to misparse.
    def evaluate_or_nil(id, expression, timeout)
      with_connection(id) do |connection|
        connection.command("Runtime.evaluate", { "expression" => expression, "returnByValue" => true },
                           timeout: timeout)
      end
    rescue BridgeTimeout
      nil
    end

    def load_wait(params)
      wanted = params[:load_timeout]
      wanted.is_a?(Numeric) && wanted.positive? ? wanted : LOAD_TIMEOUT
    end

    def attach_target(params)
      id = (params[:window_id] || params["window_id"]).to_s
      if id.empty?
        raise BridgeCallError.new("usage", "The CDP backend needs a target id from `wrangle windows --titles`")
      end

      target = targets.find { |candidate| candidate["id"] == id }
      raise BridgeCallError.new("window_gone", "The CDP target #{id} no longer exists") unless target

      wanted = params[:url] || params["url"]
      if wanted.is_a?(String) && !wanted.empty? && target["url"] != wanted
        raise BridgeCallError.new("scope_changed", "The CDP target is showing a different page")
      end

      { "window_id" => id, "tab_index" => 1, "url" => target["url"].to_s }
    end

    # Only a target this bridge created may be closed. An attached one is always left alone, which is
    # the same rule the Apple Events bridge enforces on a window it did not open.
    def close_target(params)
      id = (params[:window_id] || params["window_id"]).to_s
      unless params[:owned] == true
        raise BridgeCallError.new("bad_request", "Refusing to close a target this bridge does not own")
      end
      return { "closed" => false } unless @opened.delete(id)

      disconnect(id)
      reply = @http.get("/json/close/#{id}")
      return { "closed" => false } unless reply.status.between?(200, 299)

      { "closed" => id }
    end

    def discard(id)
      @opened.delete(id)
      disconnect(id)
      @http.get("/json/close/#{id}")
    rescue StandardError
      nil
    end

    def current_url(id)
      target = targets.find { |candidate| candidate["id"] == id }
      target && target["url"]
    end

    def connection_for(id)
      active = @connections[id]
      return active if active&.alive?

      path = "/devtools/page/#{id}"
      @connections[id] = Cdp::Connection.new(Cdp::WebSocket.connect(@endpoint, path, @startup_timeout))
    end

    def disconnect(id)
      @connections.delete(id)&.close
    rescue StandardError
      nil
    end

    # A connection that has gone away is dropped so the next call dials a new one; a page that raised
    # is still a page, and its connection is still good.
    def with_connection(id, &)
      connection_for(id).then(&)
    rescue BridgeCallError
      raise
    rescue BridgeError, IOError, SystemCallError
      disconnect(id)
      raise
    end

    def dispatch(id, page_request, timeout)
      op = (page_request["op"] || page_request[:op]).to_s
      result = with_connection(id) { |connection| run(connection, page_request, timeout) }
      return result unless result == MISSING

      # The document was replaced, so the installed runtime went with it. Reinstalling is a read, but
      # re-dispatching a mutation is not: an act whose runtime vanished is reported as a lost epoch and
      # left for the session to resolve by reading it back.
      with_connection(id) { |connection| install(connection, timeout) }
      return JSON.generate({ "status" => "epoch_lost" }) unless READ_ONLY.include?(op)

      result = with_connection(id) { |connection| run(connection, page_request, timeout) }
      raise BridgeError, "The page runtime would not install" if result == MISSING

      result
    end

    # The runtime is installed once per document; every later call ships only the request.
    def run(connection, page_request, timeout)
      expression = "window.__wrangleRun ? window.__wrangleRun(#{JSON.generate(page_request)}) " \
                   ": #{JSON.generate(MISSING)}"
      evaluate_expression(connection, expression, timeout)
    end

    def install(connection, timeout)
      snapshot = File.read(File.join(SCRIPTS, "snapshot.js"), encoding: "UTF-8")
      page = File.read(File.join(SCRIPTS, "page.js"), encoding: "UTF-8")
      # snapshot.js opens with comments, so it is parenthesised: an arrow body followed by a comment
      # and a newline would read as an empty return under automatic semicolon insertion.
      expression = "(() => {\n" \
                   "window.__wrangleSnapshot = () => (\n#{snapshot}\n);\n" \
                   "window.__wranglePage = (#{page});\n" \
                   "window.__wrangleRun = (request) => window.__wranglePage(request, window.__wrangleSnapshot);\n" \
                   "return 'installed';\n})()"
      evaluate_expression(connection, expression, timeout)
    end

    def evaluate_expression(connection, expression, timeout)
      params = { "expression" => expression, "returnByValue" => true, "awaitPromise" => true,
                 "userGesture" => true }
      result = connection.command("Runtime.evaluate", params, timeout: timeout || @request_timeout)
      if (raised = result["exceptionDetails"]).is_a?(Hash)
        described = raised.dig("exception", "description") || raised["text"]
        raise BridgeCallError.new("javascript_failed", "Chrome raised #{described}"[0, 200])
      end

      value = result.dig("result", "value")
      raise BridgeError, "The page returned #{value.class} instead of a JSON string" unless value.is_a?(String)
      raise BridgeError, "The page result exceeded #{MAX_RESULT} characters" if value.length > MAX_RESULT

      value
    end

    def decode(result)
      decoded = begin
        JSON.parse(result)
      rescue JSON::ParserError
        raise BridgeError, "The page returned invalid JSON"
      end
      raise BridgeError, "The page returned an invalid result" unless decoded.is_a?(Hash) &&
                                                                      decoded["status"].is_a?(String)

      decoded
    end

    def json(reply, what)
      unless reply.status.between?(200, 299)
        raise BridgeError, "The DevTools endpoint returned HTTP #{reply.status} for the #{what}"
      end

      parse(reply.body, what)
    end

    def parse(body, what)
      JSON.parse(body)
    rescue JSON::ParserError
      raise BridgeError, "The DevTools endpoint returned an unreadable #{what}"
    end
  end
end
