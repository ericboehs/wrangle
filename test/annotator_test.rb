# frozen_string_literal: true

require "test_helper"
require "zlib"

# Boxes drawn on a screenshot come from the observation, so the arithmetic that places them is
# what decides whether a model looking at the picture sees the right number on the right control.
class AnnotatorTest < Minitest::Test
  def png(width, height)
    row = "\x00".b + ("\xff\xff\xff".b * width)
    chunk = lambda do |type, data|
      [data.bytesize].pack("N") + type + data + [Zlib.crc32(type + data)].pack("N")
    end
    "\x89PNG\r\n\x1a\n".b + chunk.call("IHDR", [width, height, 8, 2, 0, 0, 0].pack("NNCCCCC")) +
      chunk.call("IDAT", Zlib::Deflate.deflate(row * height)) + chunk.call("IEND", "")
  end

  def test_png_size_is_read_from_the_header
    Dir.mktmpdir do |dir|
      path = File.join(dir, "shot.png")
      File.binwrite(path, png(40, 30))
      assert_equal [40, 30], Wrangle::Annotator.png_size(path)
    end
  end

  def test_a_file_that_is_not_a_png_is_refused
    Dir.mktmpdir do |dir|
      path = File.join(dir, "shot.png")
      File.write(path, "nope")
      assert_raises(Wrangle::BridgeError) { Wrangle::Annotator.png_size(path) }
    end
  end

  def test_boxes_are_clipped_to_the_image_and_slivers_dropped
    clipped = Wrangle::Annotator.clip({ "ref" => 3, "x" => -10, "y" => 5, "w" => 30, "h" => 200 }, 100, 50)
    assert_equal({ "ref" => 3, "x" => 0.0, "y" => 5.0, "w" => 20.0, "h" => 45.0 }, clipped)
    assert_nil Wrangle::Annotator.clip({ "ref" => 1, "x" => 99, "y" => 0, "w" => 10, "h" => 10 }, 100, 50)
    assert_nil Wrangle::Annotator.clip({ "ref" => 1, "x" => 200, "y" => 0, "w" => 10, "h" => 10 }, 100, 50)
  end

  def test_annotating_writes_a_picture_the_same_size
    skip "needs Swift" unless File.executable?("/usr/bin/swift")

    Dir.mktmpdir do |dir|
      input = File.join(dir, "in.png")
      output = File.join(dir, "out.png")
      File.binwrite(input, png(120, 80))
      drawn = Wrangle::Annotator.annotate(input, output, [{ "ref" => 1, "x" => 10, "y" => 10, "w" => 50, "h" => 20 },
                                                          { "ref" => 2, "x" => 500, "y" => 10, "w" => 5, "h" => 5 }],
                                          size: [120, 80])
      assert_equal 1, drawn
      assert_equal [120, 80], Wrangle::Annotator.png_size(output)
      refute_equal File.binread(input), File.binread(output)
    end
  end
end
