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

  def test_a_name_in_wrangle_ocr_is_looked_for_on_the_path
    Dir.mktmpdir do |dir|
      python = File.join(dir, "python3")
      File.write(python, "")
      File.chmod(0o755, python)

      assert_equal python, Wrangle::ScreenText.python("WRANGLE_OCR" => "python3", "PATH" => "/nowhere:#{dir}")
    end
  end

  # Stands in for Open3.popen3: the helper's stdout and stderr, written ahead.
  def helper(replies, said = "")
    started = []
    start = lambda do |*command|
      started << command
      input, = IO.pipe
      output, writer = IO.pipe
      errors, error_writer = IO.pipe
      replies.each { writer.puts(_1) }
      writer.close
      error_writer.write(said)
      error_writer.close
      [input.tap { |io| def io.puts(*) = nil }, output, errors, Thread.new { nil }]
    end
    [start, started]
  end

  def test_it_waits_for_the_helper_to_be_ready_then_asks_one_line_at_a_time
    start, started = helper(['{"ready":true}',
                             '{"lines":[["Save",1,2,3,4],["Save As",0,9,70,20,[["Save",0,9,40,20]]]]}',
                             '{"error":"bad picture"}'])
    reader = Wrangle::ScreenText.new(python: RbConfig.ruby, start:)

    lines = reader.read("/p.ppm")
    assert_equal({ "text" => "Save", "x" => 1, "y" => 2, "w" => 3, "h" => 4 }, lines.first)
    assert_equal [{ "text" => "Save", "x" => 0, "y" => 9, "w" => 40, "h" => 20 }], lines.last["words"]
    assert_raises(Wrangle::DriverUnavailable) { reader.read("/p.ppm") }
    assert_equal 1, started.length
    assert_equal Wrangle::ScreenText::HELPER, started.first.last
    reader.close
  end

  def test_a_reader_that_cannot_load_is_found_when_it_starts
    start, = helper(['{"error":"rapidocr is not installed"}'])
    error = assert_raises(Wrangle::DriverUnavailable) { Wrangle::ScreenText.new(python: RbConfig.ruby, start:).start! }

    assert_match(/rapidocr is not installed/, error.message)
  end

  def test_a_reader_that_stops_says_what_it_said_last
    start, = helper([], "Downloading model...\nMemoryError\n")
    error = assert_raises(Wrangle::DriverUnavailable) { Wrangle::ScreenText.new(python: RbConfig.ruby, start:).start! }

    assert_match(/stopped \(it said: Downloading model...\nMemoryError\)/, error.message)
  end

  def test_the_doctor_says_before_it_starts_the_reader_that_it_may_take_minutes
    start, = helper(['{"ready":true}'])
    said = StringIO.new

    state, = Wrangle::ScreenText.new(python: RbConfig.ruby, start:).check(say: said)
    assert_equal "ok", state
    assert_match(/downloads its models, which can take a few minutes/, said.string)
  end

  def test_a_wrangle_ocr_that_is_not_a_python_is_named
    old = ENV.fetch("WRANGLE_OCR", nil)
    ENV["WRANGLE_OCR"] = "/no/python"
    error = assert_raises(Wrangle::DriverUnavailable) { Wrangle::ScreenText.new(python: "/no/python").ensure! }

    assert_match(%r{\AWRANGLE_OCR=/no/python is not a python here}, error.message)
  ensure
    ENV["WRANGLE_OCR"] = old
  end

  def test_the_doctor_says_off_without_a_reader_and_no_when_it_cannot_start
    assert_equal "off", Wrangle::ScreenText.new(python: "/nowhere").check(say: StringIO.new).first

    start, = helper(['{"error":"no onnxruntime"}'])
    state, note = Wrangle::ScreenText.new(python: RbConfig.ruby, start:).check(say: StringIO.new)
    assert_equal "no", state
    assert_match(/no onnxruntime/, note)
  end

  def test_a_reader_that_cannot_be_run_says_how_to_set_it_up
    start = ->(*) { raise Errno::EACCES, "python" }
    error = assert_raises(Wrangle::DriverUnavailable) { Wrangle::ScreenText.new(python: RbConfig.ruby, start:).start! }

    assert_match(/Permission denied.*pip install rapidocr/, error.message)
  end

  def test_a_reader_that_is_not_ready_is_refused
    start, = helper(['{"hello":1}'])
    error = assert_raises(Wrangle::DriverUnavailable) { Wrangle::ScreenText.new(python: RbConfig.ruby, start:).start! }

    assert_match(/did not start: \{"hello":1\}/, error.message)
  end

  def test_a_reply_that_is_not_json_closes_the_reader_and_keeps_only_the_last_of_what_it_said
    start, = helper(['{"ready":true}', "Traceback"], "x" * 700)
    reader = Wrangle::ScreenText.new(python: RbConfig.ruby, start:)
    reader.start!
    sleep 0.05
    error = assert_raises(Wrangle::DriverUnavailable) { reader.read("/p.ppm") }

    assert_match(/\Athe text reader failed: /, error.message)
    assert error.message.end_with?("(it said: #{"x" * 600})"), error.message
    assert_nil reader.close
  end

  def test_a_reader_that_stops_without_a_word_says_only_how_to_set_it_up
    start, = helper([])
    error = assert_raises(Wrangle::DriverUnavailable) { Wrangle::ScreenText.new(python: RbConfig.ruby, start:).start! }

    assert_match(/\Athe text reader stopped; clicking by name/, error.message)
  end
end
