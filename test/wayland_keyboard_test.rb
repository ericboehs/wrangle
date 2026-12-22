# frozen_string_literal: true

require "test_helper"

# The keyboard against a stand-in compositor that reads the keymap it is passed and writes down every key.
class WaylandKeyboardTest < Minitest::Test
  def with_compositor
    Dir.mktmpdir("wl") do |dir|
      path = File.join(dir, "wayland-1")
      server = UNIXServer.new(path)
      heard = []
      keymap = +""
      thread = Thread.new { serve(server.accept, heard, keymap) }
      yield path
      thread.join(2)
      [heard, keymap]
    ensure
      server&.close
    end
  end

  def serve(socket, heard, keymap)
    pending = +"".b
    loop do
      data, _, _, *extras = socket.recvmsg(65_536, scm_rights: true)
      break if data.to_s.empty?

      extras.each { |extra| extra.unix_rights&.each { keymap << _1.read } }
      pending << data
      while pending.bytesize >= 8 && pending.bytesize >= (size = pending.byteslice(4, 4).unpack1("L") >> 16)
        object, word = pending.unpack("LL")
        body = pending.byteslice(8, size - 8)
        pending = pending.byteslice(size..)
        opcode = word & 0xFFFF
        heard << [object, opcode, body]
        announce(socket, body.unpack1("L")) if object == 1 && opcode == 1
        socket.write([body.unpack1("L"), 12 << 16, 0].pack("L3")) if object == 1 && opcode.zero?
      end
    end
  rescue SystemCallError
    nil
  end

  def announce(socket, registry)
    ["wl_seat", Wrangle::WaylandKeyboard::INTERFACE].each.with_index(1) do |name, number|
      bytes = "#{name}\0".b
      body = [number, bytes.bytesize].pack("LL") + bytes + ("\0" * (-bytes.bytesize % 4)) + [1].pack("L")
      socket.write([registry, (8 + body.bytesize) << 16].pack("LL") + body)
    end
  end

  def test_a_shortcut_is_the_real_keys_under_the_real_layout
    heard, keymap = with_compositor do |path|
      Wrangle::WaylandKeyboard.open(path, layout: "de", variant: "nodeadkeys") do |keyboard|
        keyboard.tap(*Wrangle::WaylandKeyboard.parse("ctrl+shift+Home"))
      end
    end
    keyboard = heard.reverse.find { _1[1].zero? && _1[0] != 1 && _1[2].bytesize == 8 }[0]
    events = heard.select { _1[0] == keyboard && [1, 2].include?(_1[1]) }.map do |_, opcode, body|
      opcode == 1 ? body.unpack("L3").drop(1) : [:mods, body.unpack1("L")]
    end

    assert_includes keymap, %(include "pc+de(nodeadkeys)+inet(evdev)")
    assert keymap.end_with?("\0")
    assert_equal [[29, 1], [:mods, 4], [42, 1], [:mods, 5], [102, 1], [102, 0], [42, 0], [:mods, 4], [29, 0],
                  [:mods, 0]], events
  end

  def test_key_names
    { "ctrl+a" => [["ctrl"], 30], "Page_Down" => [[], 109], "super+Return" => [["super"], 28],
      "ctrl+plus" => [%w[ctrl shift], 13], "ctrl++" => [%w[ctrl shift], 13], "alt+F4" => [["alt"], 62],
      "T" => [[], 20] }.each { |combo, keys| assert_equal keys, Wrangle::WaylandKeyboard.parse(combo), combo }
    %w[hyper+x ctrl+nope é].each { |combo| assert_raises(ArgumentError) { Wrangle::WaylandKeyboard.parse(combo) } }
  end

  def test_a_strange_layout_is_not_passed_on
    assert_includes Wrangle::WaylandKeyboard.keymap(%(us"; bad), "x\""), %(include "pc+us+inet(evdev)")
  end
end
