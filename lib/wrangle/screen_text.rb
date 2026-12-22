# frozen_string_literal: true

require "json"
require "open3"
require_relative "errors"

module Wrangle
  # Reads the text in a picture on a Linux desktop with RapidOCR, through `linux/ocr_helper.py` run by an
  # optional python: $WRANGLE_OCR (a path, or a name on PATH), or ~/.wrangle/ocr/venv/bin/python. Wrangle
  # installs nothing itself.
  class ScreenText
    HELPER = File.expand_path("linux/ocr_helper.py", __dir__)
    SETUP = "python3 -m venv ~/.wrangle/ocr/venv && ~/.wrangle/ocr/venv/bin/pip install rapidocr onnxruntime"
    MISSING = "clicking by name needs a text reader: #{SETUP} (or set WRANGLE_OCR to a python that has " \
              "rapidocr and onnxruntime)".freeze
    # A picture whose text is not read in this time is not read at all.
    SECONDS = 60
    # The reader is ready once it has loaded its models, which the first time may mean downloading them.
    START = 300
    # How much of what the reader says on stderr is kept for an error.
    TAIL = 600

    def self.python(env = ENV)
      given = env["WRANGLE_OCR"].to_s
      return File.join(env["WRANGLE_HOME"] || File.join(Dir.home, ".wrangle"), "ocr", "venv", "bin", "python") if
        given.empty?
      return given if given.include?("/")

      env["PATH"].to_s.split(File::PATH_SEPARATOR).map { File.join(_1, given) }
                 .find { File.file?(_1) && File.executable?(_1) } || given
    end

    def initialize(python: self.class.python, start: Open3.method(:popen3))
      @python = python
      @start = start
      @reader = nil
      @said = +""
    end

    def available? = File.file?(@python) && File.executable?(@python)

    def ensure!
      return if available?

      given = ENV["WRANGLE_OCR"].to_s
      raise DriverUnavailable, given.empty? ? MISSING : "WRANGLE_OCR=#{given} is not a python here; #{MISSING}"
    end

    # Starts the reader and waits until it has loaded rapidocr and its models, so a request that clicks by
    # name is refused before anything is sent when it cannot.
    def start!
      ensure!
      reader
      nil
    end

    # For `wrangle doctor`: [state, note]. Starting the reader once also fetches its models, which can take
    # minutes, so it says so first.
    def check(say: $stderr)
      return ["off", MISSING] unless available?

      say.puts("starting the text reader; the first time it downloads its models, which can take a few minutes")
      start!
      ["ok", "can click by name; reads text with #{@python}"]
    rescue DriverUnavailable => e
      ["no", "#{@python}: #{e.message}"]
    ensure
      close
    end

    # Lines of text: hashes of text, x, y, w and h in the picture's pixels, and the words' own boxes when
    # the reader gives them.
    def read(path)
      ensure!
      input, = reader
      input.puts(JSON.generate("path" => path))
      reply = answer(SECONDS)
      raise DriverUnavailable, "the text reader failed: #{reply["error"]}; #{SETUP}" if reply["error"]

      reply["lines"].map { |text, x, y, w, h, words| line(text, x, y, w, h, words) }
    rescue JSON::ParserError, Errno::EPIPE, IOError => e
      close
      raise DriverUnavailable, "the text reader failed: #{e.message}#{said}"
    end

    def close
      return unless @reader

      input, output, errors, thread = @reader
      @reader = nil
      [input, output, errors].each { _1.close unless _1.closed? }
      @drain&.join(1)
      thread.join(2) || Process.kill("KILL", thread.pid)
    rescue SystemCallError
      nil
    end

    private

    def line(text, x, y, w, h, words)
      found = { "text" => text, "x" => x, "y" => y, "w" => w, "h" => h }
      found["words"] = words.map { |word, *box| { "text" => word, **%w[x y w h].zip(box).to_h } } if words
      found
    end

    def reader
      return @reader if @reader

      @said = +""
      @reader = @start.call(@python, HELPER)
      @drain = drain(@reader[2])
      ready = answer(START)
      raise DriverUnavailable, "the text reader failed: #{ready["error"]}; #{SETUP}" if ready["error"]
      raise DriverUnavailable, "the text reader did not start: #{ready.to_json[0, 160]}" unless ready["ready"]

      @reader
    rescue SystemCallError => e
      raise DriverUnavailable, "#{@python}: #{e.message}; #{MISSING}"
    rescue DriverUnavailable, JSON::ParserError
      close
      raise
    end

    # The last of what the reader says on stderr, such as a model download or a crash.
    def drain(errors)
      Thread.new do
        errors.each_line { |text| @said = (@said + text).then { _1.length > TAIL ? _1[-TAIL..] : _1 } }
      rescue IOError
        nil
      end
    end

    def answer(seconds)
      output = @reader[1]
      waited = output.wait_readable(seconds)
      raise DriverUnavailable, "the text reader took over #{seconds} seconds#{said}" unless waited

      line = output.gets
      unless line
        @drain&.join(1)
        raise DriverUnavailable, "the text reader stopped#{said}; #{MISSING}"
      end
      JSON.parse(line)
    end

    def said
      text = @said.strip
      text.empty? ? "" : " (it said: #{text.lines.last(4).join.strip})"
    end
  end
end
