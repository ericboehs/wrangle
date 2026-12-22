# frozen_string_literal: true

require "test_helper"
require "socket"

# The pointer against a stand-in compositor that speaks just enough Wayland and writes down what it is sent.
class WaylandPointerTest < Minitest::Test
  def with_compositor(offers: ["wl_seat", Wrangle::WaylandPointer::INTERFACE])
    Dir.mktmpdir("wl") do |dir|
      path = File.join(dir, "wayland-1")
      server = UNIXServer.new(path)
      heard = []
      thread = Thread.new { serve(server.accept, offers, heard) }
      yield path
      thread.join(2)
      heard
    ensure
      server&.close
    end
  end

  def serve(socket, offers, heard)
    while (head = socket.read(8))
      object, word = head.unpack("LL")
      body = socket.read((word >> 16) - 8) || ""
      heard << [object, word & 0xFFFF, body]
      if object == 1 && (word & 0xFFFF) == 1
        offers.each_with_index { |name, index| socket.write(global(index + 7, name)) }
      elsif object == 1
        socket.write([body.unpack1("L"), 12 << 16, 0].pack("L3"))
      end
    end
  rescue SystemCallError
    nil
  end

  def global(number, name)
    bytes = "#{name}\0".b
    body = [number, bytes.bytesize].pack("LL") + bytes + ("\0" * (-bytes.bytesize % 4)) + [2].pack("L")
    [2, (8 + body.bytesize) << 16].pack("LL") + body
  end

  def pointer_events(heard) = heard.select { _1[0] == 4 }

  def test_a_click_moves_then_presses_and_releases
    heard = with_compositor do |path|
      Wrangle::WaylandPointer.open(path) do |pointer|
        pointer.move(300, 200, 1920, 1080)
        pointer.press("left")
        pointer.release("left")
      end
    end
    moved, _, pressed, _, released = pointer_events(heard)

    assert_equal [300, 200, 1920, 1080], moved[2].unpack("L5").drop(1)
    assert_equal [2, 0x110, 1], [pressed[1], *pressed[2].unpack("L3").drop(1)]
    assert_equal [0x110, 0], released[2].unpack("L3").drop(1)
    assert_equal 8, heard.find { _1[0] == 2 }[2].unpack1("L"), "binds the number the compositor gave"
  end

  def test_a_notch_up_is_negative
    heard = with_compositor { |path| Wrangle::WaylandPointer.open(path) { _1.scroll(-1) } }
    wheel = pointer_events(heard).find { _1[1] == 7 }[2].unpack("LLll")

    assert_equal [0, -15 * 256, -1], wheel.drop(1)
  end

  def test_a_desktop_without_a_virtual_pointer_says_so
    with_compositor(offers: ["wl_seat"]) do |path|
      error = assert_raises(Wrangle::DriverUnavailable) { Wrangle::WaylandPointer.open(path) { flunk } }
      assert_match(/no virtual pointer/, error.message)
    end
  end

  def test_no_desktop_at_all
    assert_raises(Wrangle::DriverUnavailable) { Wrangle::WaylandPointer.socket_path({}) }
    assert_raises(Wrangle::DriverUnavailable) { Wrangle::WaylandPointer.open("/nowhere/wayland-1") { flunk } }
  end
end
