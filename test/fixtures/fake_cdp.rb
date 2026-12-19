# frozen_string_literal: true

require "digest/sha1"
require "fileutils"
require "json"
require "socket"

# A fake Chromium DevTools endpoint: HTTP and a WebSocket on the same socket, answering the small set
# of endpoints the CDP bridge uses. It evaluates nothing — every reply is canned — because the bridge
# is what these tests hold still: the request shapes, the handshake, the framing, and who is allowed
# to close what.
class FakeCdp
  GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
  DEFAULT_TARGETS = [
    { "id" => "TARGET-A", "type" => "page", "url" => "https://fixture.test/a", "title" => "Fixture A" },
    { "id" => "WORKER-1", "type" => "service_worker", "url" => "https://fixture.test/sw.js", "title" => "" }
  ].freeze

  attr_reader :requests, :frames, :commands, :pongs, :handshakes, :errors, :port

  # A complete page.js reply, shaped like the one snapshot.js builds, for tests that drive a session
  # rather than the bridge alone.
  def self.observation(url: "https://fixture.test/new", text: "Hello from the fixture")
    JSON.generate(
      "status" => "ok",
      "state" => {
        "url" => url, "title" => "Fixture page", "text" => text,
        "actions" => [{ "id" => "e1", "kind" => "click", "role" => "link",
                        "label" => "More information...", "node" => 1,
                        "rect" => { "x" => 1, "y" => 2, "w" => 10, "h" => 10 } }],
        "scroll" => { "y" => 0, "height" => 400 }, "marker" => "marker-1",
        "page_key" => { "origin" => 1 }, "guards" => {}, "omitted_actions" => 0
      }
    )
  end

  # One keyword per failure worth reproducing; a config hash would hide the list this fixture is read for.
  def initialize(listen: nil, tcp: false, targets: nil, runtime_missing: 0, # rubocop:disable Metrics/ParameterLists, Metrics/MethodLength
                 page_reply: nil, fragment: false, ping_before_reply: false, navigate_error: nil, ready: true,
                 silent: false, exception: nil, bad_accept: false, close_status: 200, chunked: false,
                 lengthless: false, statusless: false, version_status: 200, version_body: nil,
                 refuse_upgrade: false, close_after_reply: false, pong_before_reply: false, chatter: nil,
                 cdp_error: nil, result_null: false, numeric_reply: nil, huge: false, mute_ready: false,
                 close_fails: false, endless_head: false, huge_chunk: false, endless_chunks: false,
                 stall_mid_frame: false, vanish_on_run: nil, no_upgrade_header: false, bad_frame: nil)
    @listen = listen
    @tcp = tcp
    @targets = Marshal.load(Marshal.dump(targets || DEFAULT_TARGETS))
    @runtime_missing = runtime_missing
    @page_reply = page_reply || JSON.generate({ "status" => "ok", "op" => "observe" })
    @fragment = fragment
    @ping_before_reply = ping_before_reply
    @navigate_error = navigate_error
    @ready = ready
    @silent = silent
    @exception = exception
    @bad_accept = bad_accept
    @close_status = close_status
    @chunked = chunked
    @lengthless = lengthless
    @statusless = statusless
    @version_status = version_status
    @version_body = version_body
    @refuse_upgrade = refuse_upgrade
    @close_after_reply = close_after_reply
    @pong_before_reply = pong_before_reply
    @chatter = chatter
    @cdp_error = cdp_error
    @result_null = result_null
    @numeric_reply = numeric_reply
    @huge = huge
    @mute_ready = mute_ready
    @close_fails = close_fails
    @endless_head = endless_head
    @huge_chunk = huge_chunk
    @endless_chunks = endless_chunks
    @stall_mid_frame = stall_mid_frame
    @vanish_on_run = vanish_on_run
    @no_upgrade_header = no_upgrade_header
    @bad_frame = bad_frame
    @created = 0
    @requests = []
    @frames = []
    @commands = []
    @pongs = []
    @handshakes = []
    @errors = []
    @lock = Mutex.new
  end

  def start
    @server = @tcp ? TCPServer.new("127.0.0.1", 0) : UNIXServer.new(@listen)
    @port = @server.addr[1] if @tcp
    File.chmod(0o600, @listen) unless @tcp
    @thread = Thread.new { accept }
    @thread.abort_on_exception = false
    self
  end

  def endpoint = @tcp ? "127.0.0.1:#{@port}" : @listen

  def stop
    @server&.close
    @thread&.kill
    @thread&.join(1)
    FileUtils.rm_f(@listen) if @listen
  rescue StandardError
    nil
  end

  private

  def accept
    loop do
      socket = @server.accept
      worker = Thread.new { serve(socket) }
      worker.abort_on_exception = false
    end
  rescue IOError, Errno::EBADF
    nil
  end

  def serve(socket)
    head = +""
    head << socket.readpartial(4096) until head.include?("\r\n\r\n")
    lines = head.split("\r\n")
    method, path = lines.first.to_s.split
    headers = parse_headers(lines.drop(1))
    noted = @lock.synchronize do
      @requests << { "method" => method, "path" => path, "headers" => headers }
      # Every request the bridge makes names the endpoint as localhost, because Chrome's HTTP server
      # answers for that name and for nothing else. A request that did not would be dropped in the
      # wild, so the fake drops it here too, noisily.
      headers["host"] != "localhost"
    end
    if noted
      @lock.synchronize { @errors << ArgumentError.new("request for #{path} carried Host #{headers["host"].inspect}") }
    end
    if path.start_with?("/devtools/page/")
      upgrade(socket, path, headers)
    else
      http(socket, method, path)
    end
  rescue StandardError => e
    @lock.synchronize { @errors << e }
  ensure
    begin
      socket.close
    rescue StandardError
      nil
    end
  end

  # The HTTP response is written by hand so the tests can present the shapes a real endpoint might:
  # a length, a chunk, neither, or no status line at all.
  def http(socket, method, path)
    return endless_head(socket) if @endless_head
    return huge_chunk(socket) if @huge_chunk
    return endless_chunks(socket) if @endless_chunks

    status, body = route(method, path)
    return socket.close if @close_fails && path.start_with?("/json/close/")
    return socket.write("HTTP/1.1\r\nConnection: close\r\n\r\n") if @statusless

    head = "HTTP/1.1 #{status} OK\r\nConnection: close\r\n"
    if @chunked
      socket.write("#{head}Transfer-Encoding: chunked\r\n\r\n#{chunks(body)}")
    elsif @lengthless
      socket.write("#{head}\r\n#{body}")
    else
      socket.write("#{head}Content-Length: #{body.bytesize}\r\n\r\n#{body}")
    end
  end

  def chunks(body)
    half = body.bytesize / 2
    return "#{body.bytesize.to_s(16)}\r\n#{body}\r\n0\r\n\r\n" if half.zero?

    "#{half.to_s(16)}\r\n#{body.byteslice(0, half)}\r\n" \
      "#{(body.bytesize - half).to_s(16)}\r\n#{body.byteslice(half, body.bytesize - half)}\r\n0\r\n\r\n"
  end

  # Two ways to promise a body forever: a head that never ends, and chunks that add up past any
  # sane body. The bridge has to give up on both, and give up on the second before it allocates.
  def endless_head(socket)
    pad = "a" * 1024
    socket.write("HTTP/1.1 200 OK\r\nConnection: close\r\nX-Pad: #{pad}")
    loop { socket.write("#{pad}\r\n") }
  rescue StandardError
    nil
  end

  def huge_chunk(socket)
    socket.write("HTTP/1.1 200 OK\r\nConnection: close\r\nTransfer-Encoding: chunked\r\n\r\nffffffff\r\n")
    sleep(0.2)
  rescue StandardError
    nil
  end

  def endless_chunks(socket)
    socket.write("HTTP/1.1 200 OK\r\nConnection: close\r\nTransfer-Encoding: chunked\r\n\r\n")
    chunk = "a" * (1024 * 1024)
    loop { socket.write("100000\r\n#{chunk}\r\n") }
  rescue StandardError
    nil
  end

  def parse_headers(lines)
    lines.each_with_object({}) do |line, found|
      name, value = line.split(":", 2)
      found[name.to_s.downcase] = value.to_s.strip if value
    end
  end

  def route(method, path)
    case path
    when "/json/version"
      [@version_status, @version_body || JSON.generate({ "Browser" => "FakeChrome/1.0" })]
    when "/json/list" then [200, JSON.generate(@lock.synchronize { @targets })]
    when %r{\A/json/new}
      [200, JSON.generate(create_target)]
    else
      return [404, "{}"] unless method == "GET" && path.start_with?("/json/close/")

      close_target(path.delete_prefix("/json/close/"))
    end
  end

  def create_target
    @lock.synchronize do
      @created += 1
      id = "TARGET-NEW-#{@created}"
      @targets << { "id" => id, "type" => "page", "url" => "about:blank", "title" => "" }
      { "id" => id, "type" => "page", "url" => "about:blank", "title" => "",
        "webSocketDebuggerUrl" => "ws://localhost:9222/devtools/page/#{id}" }
    end
  end

  def close_target(id)
    @lock.synchronize { @targets.reject! { |target| target["id"] == id } }
    [@close_status, "Target is closing"]
  end

  def upgrade(socket, path, headers)
    if @refuse_upgrade
      socket.write("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
      return
    end

    key = headers["sec-websocket-key"].to_s
    accept = [Digest::SHA1.digest(key + GUID)].pack("m0")
    accept = "wrong-key" if @bad_accept
    upgrade_head = @no_upgrade_header ? "" : "Upgrade: websocket\r\nConnection: Upgrade\r\n"
    socket.write("HTTP/1.1 101 Switching Protocols\r\n#{upgrade_head}Sec-WebSocket-Accept: #{accept}\r\n\r\n")
    @lock.synchronize { @handshakes << { "path" => path, "key" => key, "host" => headers["host"] } }
    send_bad_frame(socket) if @bad_frame
    read_messages(socket)
  end

  # The shapes a server is forbidden to send: a masked frame, reserved bits, and a control frame
  # long enough to be a data frame's business.
  def send_bad_frame(socket)
    case @bad_frame
    when :masked
      socket.write("#{[0x81, 0x80 | 5].pack("C*")}#{[1, 2, 3, 4].pack("C*")}hello")
    when :rsv
      socket.write("#{[0x80 | 0x40 | 0x1, 2].pack("C*")}hi")
    when :long_control
      socket.write([0x89, 126].pack("C*") + [200].pack("n") + ("p" * 200))
    when :fragmented_control
      socket.write("#{[0x09, 1].pack("C*")}p")
    end
  end

  def read_messages(socket)
    message = +"".b
    loop do
      frame = read_frame(socket)
      break if frame.nil?

      record(frame)
      case frame[:opcode]
      when 0x8
        acknowledge_close(socket, frame[:payload])
        break
      when 0x9 then write_frame(socket, 0xA, frame[:payload])
      when 0xA then @lock.synchronize { @pongs << frame[:payload] }
      when 0x1, 0x2, 0x0
        message << frame[:payload]
        next unless frame[:fin]

        handle(socket, message)
        message = +"".b
      end
    end
  end

  def record(frame)
    @lock.synchronize do
      @frames << { "opcode" => frame[:opcode], "masked" => frame[:masked], "fin" => frame[:fin],
                   "bytes" => frame[:payload].bytesize }
    end
  end

  def read_frame(socket)
    lead = socket.read(2)
    return nil if lead.nil? || lead.bytesize < 2

    fin = lead.getbyte(0).anybits?(0x80)
    opcode = lead.getbyte(0) & 0x0F
    masked = lead.getbyte(1).anybits?(0x80)
    length = lead.getbyte(1) & 0x7F
    length = socket.read(2).unpack1("n") if length == 126
    length = socket.read(8).unpack1("Q>") if length == 127
    mask = masked ? socket.read(4) : nil
    payload = length.zero? ? +"".b : socket.read(length)
    payload = unmask(payload, mask) if mask
    { fin: fin, opcode: opcode, masked: masked, payload: payload.to_s }
  rescue IOError, Errno::ECONNRESET, NoMethodError
    nil
  end

  def unmask(payload, mask)
    payload.bytes.each_with_index.map { |byte, index| byte ^ mask.getbyte(index % 4) }.pack("C*")
  end

  def write_frame(socket, opcode, payload, fin: true)
    data = payload.to_s.b
    head = [(fin ? 0x80 : 0) | opcode]
    if data.bytesize < 126
      head << data.bytesize
    elsif data.bytesize < 65_536
      head << 126
      head.concat([data.bytesize].pack("n").bytes)
    else
      head << 127
      head.concat([data.bytesize].pack("Q>").bytes)
    end
    socket.write(head.pack("C*") + data)
  end

  def handle(socket, text)
    message = JSON.parse(text)
    return unless message.is_a?(Hash) && message.key?("id")

    @lock.synchronize { @commands << { "method" => message["method"], "params" => message["params"] || {} } }
    return if @silent
    return if @closed_sent
    return reply_error(socket, message["id"]) if @cdp_error

    case message["method"]
    when "Runtime.evaluate" then reply_evaluate(socket, message)
    when "Page.navigate" then reply_navigate(socket, message)
    else reply(socket, message["id"], {})
    end
  rescue JSON::ParserError
    nil
  end

  def reply_error(socket, id)
    body = JSON.generate({ "id" => id, "error" => { "message" => @cdp_error } })
    write_frame(socket, 0x1, body)
  end

  def reply_navigate(socket, message)
    return reply(socket, message["id"], { "errorText" => @navigate_error }) if @navigate_error

    url = message.dig("params", "url")
    @lock.synchronize do
      @targets.each { |target| target["url"] = url if target["url"] == "about:blank" }
    end
    reply(socket, message["id"], { "frameId" => "FRAME-1" })
  end

  def reply_evaluate(socket, message)
    value, raised = evaluate(message.dig("params", "expression").to_s)
    return if value == :mute
    return stall_mid_frame(socket) if value == :stall
    return vanish(socket, message["id"]) if value == :vanish

    result = if @result_null
               { "result" => nil }
             else
               { "result" => { "type" => value.is_a?(String) ? "string" : "number", "value" => value } }
             end
    result["exceptionDetails"] = raised if raised
    reply(socket, message["id"], result)
    return unless @close_after_reply

    @closed_sent = true
    write_frame(socket, 0x8, "bye")
  end

  # The other end may have closed already; the record of its frame is what matters here.
  def acknowledge_close(socket, payload)
    write_frame(socket, 0x8, payload)
  rescue StandardError
    nil
  end

  def evaluate(expression)
    return [:mute, nil] if @mute_ready && expression.include?("document.readyState")
    return [:stall, nil] if @stall_mid_frame && expression.include?("document.readyState")
    return [@numeric_reply, nil] if @numeric_reply
    return [:vanish, nil] if @vanish_on_run && expression.include?("__wrangleRun ?")

    if @exception
      [nil, { "text" => "Uncaught", "exception" => { "description" => @exception } }]
    elsif expression.include?("__wrangleSnapshot =")
      ["installed", nil]
    elsif expression.include?("__wrangleRun ?")
      expression.include?('"op":"read"') ? read_reply : run_reply
    elsif expression.include?("document.readyState")
      [@ready ? "https://fixture.test/ready" : nil, nil]
    else
      [nil, nil]
    end
  end

  # A whole-page read answers with the text the observation already carries, as one page of it.
  def read_reply
    state = JSON.parse(@page_reply)["state"] || {}
    text = state["text"].to_s
    [JSON.generate({ "status" => "ok", "url" => state["url"], "title" => state["title"], "offset" => 0,
                     "total" => text.length, "text" => text }), nil]
  end

  def run_reply
    return ["x" * 4_000_001, nil] if @huge

    @lock.synchronize do
      if @runtime_missing.positive?
        @runtime_missing -= 1
        return ["__wrangle_runtime_missing__", nil]
      end
    end
    [@page_reply, nil]
  end

  # A frame header that promises 1000 bytes and then goes quiet. The bridge read part of it, so the
  # connection can never be used again.
  def stall_mid_frame(socket)
    socket.write([0x81, 126].pack("C*") + [1000].pack("n") + ("x" * 10))
    20.times { sleep(0.1) }
  rescue StandardError
    nil
  end

  # The target the scope check just found is gone by the time Runtime.evaluate lands, which is two
  # requests apart in the bridge and one race in the browser.
  def vanish(socket, id)
    @lock.synchronize { @targets.reject! { |target| target["id"] == @vanish_on_run } }
    write_frame(socket, 0x1, JSON.generate({ "id" => id, "error" => { "message" => "No target with given id found" } }))
  end

  def reply(socket, id, result)
    body = JSON.generate({ "id" => id, "result" => result })
    write_frame(socket, 0x9, "keepalive") if @ping_before_reply
    write_frame(socket, 0xA, "hello") if @pong_before_reply
    write_frame(socket, 0x1, @chatter) if @chatter
    write(socket, body)
  end

  def write(socket, body)
    return write_frame(socket, 0x1, body) unless @fragment

    half = body.bytesize / 2
    write_frame(socket, 0x1, body.byteslice(0, half), fin: false)
    write_frame(socket, 0x0, body.byteslice(half, body.bytesize - half))
  end
end
