# frozen_string_literal: true

require_relative "wayland_connection"

module Wrangle
  # Moves, clicks and scrolls on this Wayland desktop through its virtual pointer
  # (zwlr_virtual_pointer_v1). Hyprland and the wlroots compositors have it.
  class WaylandPointer < WaylandConnection
    BUTTONS = { "left" => 0x110, "right" => 0x111, "middle" => 0x112 }.freeze
    INTERFACE = "zwlr_virtual_pointer_manager_v1"
    NOTCH = 15 # what one notch of a wheel is worth on Wayland

    def initialize(socket, timeout: 3)
      super
      manager = bind(INTERFACE)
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

    private

    def button_state(button, state)
      send_message(@pointer, 2, [time, BUTTONS.fetch(button), state].pack("L3"))
      frame
    end

    def frame = send_message(@pointer, 4, "")
  end
end
