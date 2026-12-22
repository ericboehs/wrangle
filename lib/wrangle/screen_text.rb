# frozen_string_literal: true

require "json"
require "open3"
require_relative "errors"

module Wrangle
  # Reads the text in a picture on a Linux desktop with RapidOCR, through `linux/ocr_helper.py` run by an
  # optional python: $WRANGLE_OCR, or ~/.wrangle/ocr/venv/bin/python. Wrangle installs nothing itself.
  class ScreenText
    HELPER = File.expand_path("linux/ocr_helper.py", __dir__)
    SETUP = "python3 -m venv ~/.wrangle/ocr/venv && ~/.wrangle/ocr/venv/bin/pip install rapidocr onnxruntime"
    MISSING = "clicking by name needs a text reader: #{SETUP} (or set WRANGLE_OCR to a python that has " \
              "rapidocr and onnxruntime)".freeze
    # A picture whose text is not read in this time is not read at all.
    SECONDS = 60

    def self.python(env = ENV)
      given = env["WRANGLE_OCR"].to_s
      return given unless given.empty?

      File.join(env["WRANGLE_HOME"] || File.join(Dir.home, ".wrangle"), "ocr", "venv", "bin", "python")
    end

    def initialize(python: self.class.python, start: Open3.method(:popen2))
      @python = python
      @start = start
      @reader = nil
    end

    def available? = File.file?(@python) && File.executable?(@python)

    def ensure!
      return if available?

      given = ENV["WRANGLE_OCR"].to_s
      raise DriverUnavailable, given.empty? ? MISSING : "WRANGLE_OCR=#{given} is not a python here; #{MISSING}"
    end

    # For `wrangle doctor`: [state, note].
    def check
      return ["off", MISSING] unless available?

      output, status = Open3.capture2e(@python, "-c", "import rapidocr, onnxruntime")
      return ["ok", "can click by name; reads text with #{@python}"] if status.success?

      ["no", "#{@python} has no rapidocr: #{output.lines.last.to_s.strip}; #{SETUP}"]
    rescue SystemCallError => e
      ["no", "#{@python}: #{e.message}"]
    end

    # Lines of text: hashes of text, x, y, w and h in the picture's pixels. side: how many pixels its
    # longer side is shrunk to before the text is looked for.
    def read(path, side:)
      ensure!
      input, output = reader
      input.puts(JSON.generate("path" => path, "side" => side))
      raise DriverUnavailable, "the text reader took over #{SECONDS} seconds" unless output.wait_readable(SECONDS)

      reply = JSON.parse(output.gets || raise(DriverUnavailable, "the text reader stopped; #{MISSING}"))
      raise DriverUnavailable, "the text reader failed: #{reply["error"]}; #{SETUP}" if reply["error"]

      reply["lines"].map { |text, x, y, w, h| { "text" => text, "x" => x, "y" => y, "w" => w, "h" => h } }
    rescue JSON::ParserError, Errno::EPIPE, IOError => e
      close
      raise DriverUnavailable, "the text reader failed: #{e.message}"
    end

    def close
      return unless @reader

      input, output, thread = @reader
      @reader = nil
      input.close unless input.closed?
      output.close unless output.closed?
      thread.join(2) || Process.kill("KILL", thread.pid)
    rescue SystemCallError
      nil
    end

    private

    def reader
      @reader ||= @start.call(@python, HELPER, err: File::NULL)
      @reader.first(2)
    rescue SystemCallError => e
      raise DriverUnavailable, "#{@python}: #{e.message}; #{MISSING}"
    end
  end
end
