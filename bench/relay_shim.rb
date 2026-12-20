# frozen_string_literal: true

# Guest half of the OpenAI relay (see bench/openai-relay). Serves plain HTTP on the guest's
# loopback and tunnels each request over this process's stdio to the host, which adds the key and
# calls OpenAI. The guest never holds a key and needs no inbound network.
#
#   ruby relay_shim.rb PORT        (started by the host relay through `tart exec -i`)
#
# Wire format, one JSON object per line: to the host {"id","path","body"}; back
# {"id","status","body"}. Requests may overlap (a planner rescue races an early-done check).
require "json"
require "socket"
require_relative "relay_pid"

port = Integer(ARGV.fetch(0, "8799"))
PID_FILE = "/tmp/wrangle-relay-shim.pid"
# A shim left by an interrupted run is this same program; its recorded pid is ended before binding.
if File.exist?(PID_FILE)
  begin
    pid = Integer(File.read(PID_FILE))
    if RelayPid.shim?(pid) { |id| IO.popen(["ps", "-o", "command=", "-p", id.to_s], &:read) }
      Process.kill("TERM", pid)
      sleep 0.3
    end
  rescue ArgumentError, Errno::ESRCH, Errno::EPERM
    nil
  end
end
File.write(PID_FILE, Process.pid.to_s)
at_exit { File.delete(PID_FILE) if File.exist?(PID_FILE) && File.read(PID_FILE) == Process.pid.to_s }
# tart exec carries no locale; the wire is UTF-8 JSON either way.
$stdin.set_encoding("UTF-8")
$stdout.set_encoding("UTF-8")
server = TCPServer.new("127.0.0.1", port)
$stdout.sync = true
writer = Mutex.new
waiting = {}
lock = Mutex.new
next_id = 0

Thread.new do
  $stdin.each_line do |line|
    reply = JSON.parse(line)
    queue = lock.synchronize { waiting.delete(reply["id"]) }
    queue&.push(reply)
  rescue JSON::ParserError
    next
  end
  exit(0) # the host went away
end

warn "relay shim listening on 127.0.0.1:#{port}"
loop do
  client = server.accept
  Thread.new(client) do |socket|
    request_line = socket.gets.to_s
    _method, path, = request_line.split
    headers = {}
    while (header = socket.gets) && header != "\r\n"
      name, value = header.split(":", 2)
      headers[name.downcase] = value.to_s.strip
    end
    body = socket.read(headers.fetch("content-length", "0").to_i).to_s.force_encoding("UTF-8")
    id = lock.synchronize { next_id += 1 }
    queue = Queue.new
    lock.synchronize { waiting[id] = queue }
    writer.synchronize { $stdout.puts(JSON.generate("id" => id, "path" => path, "body" => body)) }
    reply = queue.pop(timeout: 120) || { "status" => 504, "body" => '{"error":"relay timeout"}' }
    payload = reply["body"].to_s.b
    socket.write("HTTP/1.1 #{reply["status"]} Relay\r\nContent-Type: application/json\r\n" \
                 "Content-Length: #{payload.bytesize}\r\nConnection: close\r\n\r\n#{payload}")
  rescue StandardError => e
    warn "relay shim: #{e.class}: #{e.message}"
  ensure
    socket.close
  end
end
