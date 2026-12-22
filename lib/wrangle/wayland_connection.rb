# frozen_string_literal: true

require "socket"
require_relative "errors"

module Wrangle
  # A few small messages to the Wayland compositor over its own socket, so no tool has to be installed
  # for them. WaylandPointer and WaylandKeyboard build on it.
  class WaylandConnection
    DISPLAY_ID = 1 # the only object that exists before anything is asked for

    def self.socket_path(env = ENV)
      name = env["WAYLAND_DISPLAY"].to_s
      raise DriverUnavailable, "there is no Wayland desktop here (WAYLAND_DISPLAY is not set)" if name.empty?

      name.start_with?("/") ? name : File.join(env.fetch("XDG_RUNTIME_DIR", "/run/user/#{Process.uid}"), name)
    end

    # Opens one for the block, and returns once the compositor has taken every event.
    def self.open(path = socket_path, **)
      socket = UNIXSocket.new(path)
      device = new(socket, **)
      yield(device).tap { device.finish }
    rescue SystemCallError, IOError => e
      raise DriverUnavailable, "the Wayland desktop at #{path} did not answer: #{e.message}"
    ensure
      socket&.close
    end

    def initialize(socket, timeout: 3)
      @socket = socket
      @timeout = timeout
      @buffer = +"".b
      @last_id = DISPLAY_ID
      @registry = new_id
      send_message(DISPLAY_ID, 1, [@registry].pack("L")) # get_registry
    end

    def finish = roundtrip

    private

    # The compositor takes new numbers only in order.
    def new_id = @last_id += 1
    def time = (Process.clock_gettime(Process::CLOCK_MONOTONIC) * 1000).to_i & 0xFFFFFFFF

    # Takes one of the things the compositor offers, and returns its object number.
    def bind(interface)
      @offered ||= globals
      number = @offered[interface] or raise DriverUnavailable, "this desktop offers no #{interface}"
      new_id.tap do |id|
        send_message(@registry, 0, [number].pack("L") + string(interface) + [1, id].pack("LL"))
      end
    end

    def string(text)
      bytes = "#{text}\0".b
      [bytes.bytesize].pack("L") + bytes + ("\0".b * (-bytes.bytesize % 4))
    end

    # file: a descriptor that travels beside the message.
    def send_message(object, opcode, body, file: nil)
      message = [object, ((8 + body.bytesize) << 16) | opcode].pack("LL") + body
      return @socket.write(message) unless file

      @socket.sendmsg(message, 0, nil, Socket::AncillaryData.unix_rights(file))
    end

    # Interface name => its number, for everything the compositor offers.
    def globals
      found = {}
      roundtrip do |object, opcode, body|
        next unless object == @registry && opcode.zero?

        number, length = body.unpack("LL")
        found[body.byteslice(8, length - 1)] = number
      end
      found
    end

    # Asks for a sign of life and reads up to it. What was sent before has been handled by then.
    def roundtrip
      callback = new_id
      send_message(DISPLAY_ID, 0, [callback].pack("L")) # sync
      loop do
        object, opcode, body = read_message
        return if object == callback

        raise DriverUnavailable, "the desktop refused: #{body.byteslice(12..).delete("\0")}" if
          object == DISPLAY_ID && opcode.zero?

        yield(object, opcode, body) if block_given?
      end
    end

    def read_message
      object, head = fill(8).unpack("LL")
      [object, head & 0xFFFF, fill((head >> 16) - 8)]
    end

    def fill(count)
      while @buffer.bytesize < count
        raise DriverTimeout, "the desktop did not answer in #{@timeout} s" unless @socket.wait_readable(@timeout)

        @buffer << @socket.readpartial(65_536)
      end
      @buffer.slice!(0, count)
    end
  end
end
