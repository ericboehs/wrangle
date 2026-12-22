# frozen_string_literal: true

require "tempfile"
require_relative "wayland_connection"

module Wrangle
  # Presses a key, alone or with modifiers, through the compositor's virtual keyboard
  # (zwp_virtual_keyboard_v1), with the desktop's own layout and the keycodes of a real keyboard.
  # wtype makes up its own keycodes, and apps that look shortcuts up by keycode, as GTK 3 does, then
  # ignore Home, ctrl+a and the rest.
  class WaylandKeyboard < WaylandConnection
    INTERFACE = "zwp_virtual_keyboard_manager_v1"
    # Modifier => its bit in the modifier state, and the key that is held down for it.
    MODIFIERS = { "shift" => [1, 42], "ctrl" => [4, 29], "alt" => [8, 56], "super" => [64, 125] }.freeze
    ROWS = { 16 => "qwertyuiop", 30 => "asdfghjkl", 44 => "zxcvbnm", 2 => "1234567890" }.freeze
    # Key name => evdev keycode.
    CODES = ROWS.flat_map { |first, keys| keys.chars.zip(first.step.take(keys.length)) }.to_h.merge(
      { "Escape" => 1, "minus" => 12, "equal" => 13, "BackSpace" => 14, "Tab" => 15, "bracketleft" => 26,
        "bracketright" => 27, "Return" => 28, "semicolon" => 39, "apostrophe" => 40, "grave" => 41,
        "backslash" => 43, "comma" => 51, "period" => 52, "slash" => 53, "space" => 57, "Print" => 99,
        "Home" => 102, "Up" => 103, "Page_Up" => 104, "Left" => 105, "Right" => 106, "End" => 107,
        "Down" => 108, "Page_Down" => 109, "Insert" => 110, "Delete" => 111, "Menu" => 127 },
      (1..10).to_h { ["F#{_1}", 58 + _1] }, { "F11" => 87, "F12" => 88 }
    ).freeze
    # Keys that another key makes with shift held.
    SHIFTED = { "plus" => "equal", "underscore" => "minus" }.freeze

    # "ctrl+shift+t" => the held modifiers and the key's code; anything unknown is refused.
    def self.parse(combo)
      *held, name = combo.split("+", -1).then { |parts| parts.last.empty? ? [*parts[0..-3], "plus"] : parts }
      held.each { |word| raise ArgumentError, "unknown modifier: #{word}" unless MODIFIERS.key?(word) }
      if SHIFTED.key?(name)
        held |= ["shift"]
        name = SHIFTED[name]
      end
      code = CODES[name.length == 1 ? name.downcase : name]
      raise ArgumentError, "unknown key: #{name}" unless code

      [held, code]
    end

    def self.keymap(layout, variant)
      layout = "us" unless layout.to_s.match?(/\A[a-z]{2,8}\z/)
      variant = "(#{variant})" if variant.to_s.match?(/\A[A-Za-z0-9_-]+\z/)
      <<~XKB
        xkb_keymap {
          xkb_keycodes { include "evdev+aliases(qwerty)" };
          xkb_types { include "complete" };
          xkb_compat { include "complete" };
          xkb_symbols { include "pc+#{layout}#{variant if variant.to_s.start_with?("(")}+inet(evdev)" };
        };
      XKB
    end

    def initialize(socket, layout: "us", variant: nil, timeout: 3)
      super(socket, timeout:)
      seat = bind("wl_seat")
      manager = bind(INTERFACE)
      @keyboard = new_id
      send_message(manager, 0, [seat, @keyboard].pack("LL")) # create_virtual_keyboard
      upload(self.class.keymap(layout, variant))
    end

    # Holds the modifiers, taps the key, lets go.
    def tap(held, code)
      mask = 0
      held.each do |name|
        bit, key = MODIFIERS.fetch(name)
        key_state(key, 1)
        modifiers(mask |= bit)
      end
      key_state(code, 1)
      key_state(code, 0)
      held.reverse_each do |name|
        bit, key = MODIFIERS.fetch(name)
        key_state(key, 0)
        modifiers(mask &= ~bit)
      end
    end

    private

    def upload(text)
      Tempfile.create("wrangle-keymap") do |file|
        file.write(text, "\0")
        file.flush
        file.rewind
        send_message(@keyboard, 0, [1, text.bytesize + 1].pack("LL"), file:) # keymap: XKB text v1
        roundtrip
      end
    end

    def key_state(code, state) = send_message(@keyboard, 1, [time, code, state].pack("L3"))
    def modifiers(mask) = send_message(@keyboard, 2, [mask, 0, 0, 0].pack("L4"))
  end
end
