# frozen_string_literal: true

require "test_helper"

# The optional text reader: where its python is, and how its replies are read. No real OCR runs here.
class ScreenTextTest < Minitest::Test
  def test_the_python_comes_from_wrangle_ocr_or_the_wrangle_home
    assert_equal "/opt/py", Wrangle::ScreenText.python("WRANGLE_OCR" => "/opt/py")
    assert_equal "/w/ocr/venv/bin/python", Wrangle::ScreenText.python("WRANGLE_HOME" => "/w")
  end

  def test_a_missing_reader_says_how_to_set_it_up
    error = assert_raises(Wrangle::DriverUnavailable) { Wrangle::ScreenText.new(python: "/nowhere").ensure! }

    assert_includes error.message, "~/.wrangle/ocr/venv/bin/pip install rapidocr onnxruntime"
  end

  def test_it_asks_the_helper_one_line_at_a_time_and_keeps_it_up
    replies = ['{"lines":[["Save",1,2,3,4]]}', '{"error":"bad picture"}']
    started = []
    start = lambda do |*command, **|
      started << command
      input, = IO.pipe
      output, writer = IO.pipe
      replies.each { writer.puts(_1) }
      [input.tap { |io| def io.puts(*) = nil }, output, Thread.new { nil }]
    end
    reader = Wrangle::ScreenText.new(python: RbConfig.ruby, start:)

    assert_equal [{ "text" => "Save", "x" => 1, "y" => 2, "w" => 3, "h" => 4 }], reader.read("/p.png", side: 960)
    assert_raises(Wrangle::DriverUnavailable) { reader.read("/p.png", side: 1600) }
    assert_equal 1, started.length
    assert_equal Wrangle::ScreenText::HELPER, started.first.last
    reader.close
  end
end
