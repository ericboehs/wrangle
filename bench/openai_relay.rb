# frozen_string_literal: true

require "json"
require "net/http"
require "open3"
require "uri"

# Host half of the OpenAI relay. Starts bench/relay_shim.rb inside the VM through `tart exec -i`
# and answers its requests over that process's stdio: each one is checked against a short path
# allowlist, sent to api.openai.com with this Mac's key, and the response goes back. The key
# never crosses into the guest, and the guest needs no inbound network (the host firewall blocks
# the VM bridge anyway).
class OpenAIRelay
  PATHS = %w[/v1/decisions /v1/responses].freeze
  UPSTREAM = "https://api.openai.com"
  PORT = 8799

  def initialize(vm_name:, key: ENV.fetch("OPENAI_API_KEY", nil), ruby: nil, shim: nil, port: PORT)
    raise ArgumentError, "OPENAI_API_KEY is not set on the host" if key.to_s.empty?

    @vm = vm_name
    @key = key
    @port = port
    @ruby = ruby || ENV.fetch("WRANGLE_VM_RUBY", "/Users/admin/.rbenv/versions/4.0.10/bin/ruby")
    @shim = shim || "/Volumes/My Shared Files/wrangle/bench/relay_shim.rb"
    @writer = Mutex.new
  end

  def base = "http://127.0.0.1:#{@port}"

  def start
    @input, @output, @error, @wait = Open3.popen3("tart", "exec", "-i", @vm, @ruby, @shim, @port.to_s)
    @reader = Thread.new { serve }
    @stderr = Thread.new { @error.each_line { |line| warn "[relay] #{line}" if ENV["WRANGLE_RELAY_DEBUG"] } }
    sleep 1.5 # the shim binds before the first request
    self
  end

  # Closing stdin ends the shim (its reader sees EOF); the TERM is for the local tart process.
  def stop
    @input&.close
    Process.kill("TERM", @wait.pid) if @wait&.alive?
    @wait&.join(3)
  rescue IOError, Errno::ESRCH
    nil
  end

  private

  def serve
    @output.each_line do |line|
      request = JSON.parse(line)
      Thread.new(request) { |item| answer(item) }
    rescue JSON::ParserError
      next
    end
  end

  def answer(request)
    status, body = forward(request["path"].to_s, request["body"].to_s)
    dump(request, status, body)
    reply = JSON.generate("id" => request["id"], "status" => status, "body" => body)
    @writer.synchronize do
      @input.puts(reply)
      @input.flush
    end
  rescue IOError
    nil
  end

  # WRANGLE_RELAY_DUMP=FILE keeps each request and reply (bench fixtures only) for debugging.
  def dump(request, status, body)
    path = ENV.fetch("WRANGLE_RELAY_DUMP", nil)
    return unless path

    @writer.synchronize do
      File.open(path, "a") do |file|
        file.puts(JSON.generate("path" => request["path"], "request" => request["body"], "status" => status,
                                "reply" => body))
      end
    end
  end

  def forward(path, body)
    return [403, '{"error":"path not relayed"}'] unless PATHS.include?(path)

    uri = URI.parse("#{UPSTREAM}#{path}")
    request = Net::HTTP::Post.new(uri)
    request["Authorization"] = "Bearer #{@key}"
    request["Content-Type"] = "application/json"
    request.body = body
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 20, read_timeout: 90) do |http|
      http.request(request)
    end
    [response.code.to_i, response.body.to_s.dup.force_encoding("UTF-8").scrub]
  rescue StandardError => e
    [502, JSON.generate("error" => "relay upstream: #{e.class}")]
  end
end
