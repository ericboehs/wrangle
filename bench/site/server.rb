#!/usr/bin/env ruby
# frozen_string_literal: true

# A tiny HTTP server for the benchmark's fixture pages. It serves bench/site and records every
# request (method, path, query, form fields) as one JSON line, so a task is checked against what the
# browser actually sent rather than against what an agent says it did.
#
#   ruby bench/site/server.rb PORT LOGFILE

require "json"
require "socket"
require "uri"
require "tmpdir"

ROOT = __dir__
port = Integer(ARGV.fetch(0, "8766"))
log = ARGV.fetch(1, File.join(Dir.tmpdir, "wrangle-bench-site.jsonl"))
TYPES = { ".html" => "text/html; charset=utf-8", ".js" => "text/javascript", ".css" => "text/css" }.freeze

def respond(client, status, body, type = "text/html; charset=utf-8")
  client.write("HTTP/1.1 #{status}\r\nContent-Type: #{type}\r\nContent-Length: #{body.bytesize}\r\n" \
               "Cache-Control: no-store\r\nConnection: close\r\n\r\n#{body}")
end

def form(text) = URI.decode_www_form(text.to_s).to_h

server = TCPServer.new(ARGV[2] || "127.0.0.1", port)
warn "bench site on http://127.0.0.1:#{port} logging to #{log}"
loop do
  client = server.accept
  Thread.new(client) do |socket|
    line = socket.gets.to_s
    verb, target = line.split
    headers = {}
    while (header = socket.gets) && header != "\r\n"
      name, value = header.split(":", 2)
      headers[name.downcase] = value.to_s.strip
    end
    body = headers["content-length"] ? socket.read(Integer(headers["content-length"])) : ""
    uri = URI.parse(target.to_s)
    entry = { "at" => Time.now.to_f, "method" => verb, "path" => uri.path,
              "query" => form(uri.query), "form" => verb == "GET" ? {} : form(body) }
    File.open(log, "a") { |file| file.puts(JSON.generate(entry)) } unless uri.path == "/favicon.ico"

    path = uri.path == "/" ? "/index.html" : uri.path
    file = File.expand_path(File.join(ROOT, path))
    if file.start_with?(ROOT) && File.file?(file)
      respond(socket, "200 OK", File.read(file), TYPES.fetch(File.extname(file), "text/plain"))
    else
      # Every other path is an endpoint a page posts to; it answers with a page saying it worked.
      respond(socket, "200 OK", "<!doctype html><title>Done</title><h1>Received</h1><p>#{uri.path}</p>")
    end
  rescue StandardError => e
    warn "bench site: #{e.class}: #{e.message}"
  ensure
    socket.close
  end
end
