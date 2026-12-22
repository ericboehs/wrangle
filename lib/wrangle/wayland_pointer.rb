# frozen_string_literal: true

require "socket"
require_relative "errors"

module Wrangle
  # Moves, clicks and scrolls on this Wayland desktop through its virtual pointer
  # (zwlr_virtual_pointer_v1), spoken over the compositor's own socket: a few small messages, so no tool
  # has to be installed for it. Hyprland and the wlroots compositors have it.
  class WaylandPointer
    BUTTONS = { "left" => 0x110, "right" => 0x111, "middle" => 0x112 }.freeze
    INTERFACE = "zwlr_virtual_pointer_manager_v1"
    NOTCH = 15 # what one notch of a wheel is worth on Wayland

    DISPLAY_ID = 1 # the only object that exists before anything is asked for

    def self.socket_path(env = ENV)
      name = env["WAYLAND_DISPLAY"].to_s
      raise DriverUnavailable, "there is no Wayland desktop here (WAYLAND_DISPLAY is not set)" if name.empty?

      name.start_with?("/") ? name : File.join(env.fetch("XDG_RUNTIME_DIR", "/run/user/#{Process.uid}"), name)
    end

    # Opens the pointer for the block, and returns once the compositor has taken every event.
    def self.open(path = socket_path)
      socket = UNIXSocket.new(path)
      pointer = new(socket)
      yield(pointer).tap { pointer.finish }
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
      offered = globals[INTERFACE] or
        raise DriverUnavailable, "this desktop offers no virtual pointer (#{INTERFACE})"
      manager = new_id
      send_message(@registry, 0, [offered].pack("L") + string(INTERFACE) + [1, manager].pack("LL")) # bind
      @pointer = new_id
      send_message(manager, 0, [0, @pointer].pack("LL")) # create_virtual_pointer
    end

    # A point in a space of width x height that stands for the whole desktop.
    def move(x, y, width, height)
      send_message(@pointer, 1, [time, x, y, width, height].pack("L5"))
      frame
    end

    def press(button) = button_state(button, 1)
    def release(button) = button_state(button, 0)

    # Down and right are positive.
    def scroll(notches, horizontal: false)
      axis = horizontal ? 1 : 0
      send_message(@pointer, 5, [0].pack("L")) # axis_source: a wheel
      send_message(@pointer, 7, [time, axis, notches * NOTCH * 256, notches].pack("LLll")) # axis_discrete
      frame
    end

    def finish = roundtrip

    private

    # The compositor takes new numbers only in order.
    def new_id = @last_id += 1

    def button_state(button, state)
      send_message(@pointer, 2, [time, BUTTONS.fetch(button), state].pack("L3"))
      frame
    end

    def frame = send_message(@pointer, 4, "")
    def time = (Process.clock_gettime(Process::CLOCK_MONOTONIC) * 1000).to_i & 0xFFFFFFFF

    def string(text)
      bytes = "#{text}\0".b
      [bytes.bytesize].pack("L") + bytes + ("\0".b * (-bytes.bytesize % 4))
    end

    def send_message(object, opcode, body)
      @socket.write([object, ((8 + body.bytesize) << 16) | opcode].pack("LL") + body)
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
