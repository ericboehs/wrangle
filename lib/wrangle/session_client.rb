# frozen_string_literal: true

require "json"
require "socket"

require_relative "errors"

module Wrangle
  # Talks to a SessionServer over its socket. One request, one reply, one connection.
  class SessionClient
    START_POLL = 0.1

    def self.socket_path(name)
      File.join(ENV["WRANGLE_HOME"] || File.join(Dir.home, ".wrangle"), "#{name}.sock")
    end

    def initialize(socket_path)
      @socket_path = socket_path
    end

    # Wait for a server that was just spawned to start answering. A server binds its socket only once
    # its window is open, so a slow start is not a failed one. A server that has exited never will
    # answer, so it is reported the moment it is gone instead of at the deadline. `server` is the
    # Process::Waiter that Process.detach returned for it.
    def await_start(server, within:)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + within
      until running?
        raise SessionStartError, "The session exited before it started (#{ending(server.value)})" unless server.alive?
        if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
          raise SessionStartError, "The session did not start within #{within} seconds, " \
                                   "and its server (pid #{server.pid}) is still running"
        end

        sleep START_POLL
      end
    end

    def running?
      File.socket?(@socket_path) && begin
        call("status")
        true
      rescue Wrangle::Error
        false
      end
    end

    def call(op, **params)
      socket = UNIXSocket.new(@socket_path)
      socket.puts(JSON.generate(params.merge(op: op)))
      reply = socket.gets
      raise BridgeError, "The wrangle session closed without replying" unless reply

      JSON.parse(reply)
    rescue Errno::EPIPE, Errno::ECONNRESET, Errno::ENOTCONN
      # The session was there when the connection opened and gone before it answered. Same outcome as
      # a reply that never came, and a caller should not have to know the difference at errno level —
      # macOS reports this as any of three errnos depending on how far the write got.
      raise BridgeError, "The wrangle session closed without replying"
    rescue Errno::ENOENT, Errno::ECONNREFUSED
      raise BridgeError, "No wrangle session at #{@socket_path}. Start one with `wrangle open <url>`."
    ensure
      socket&.close
    end

    private

    def ending(status)
      status.signaled? ? "killed by signal #{status.termsig}" : "exit status #{status.exitstatus}"
    end
  end
end
