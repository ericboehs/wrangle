# frozen_string_literal: true

# Loaded by RUBYOPT into the `wrangle` programs that tests start, and into nothing else those start. Test code only:
# neither the gem nor exe/wrangle knows of it.
if $PROGRAM_NAME.end_with?("exe/wrangle")
  # What such a program ran counts too: coverage_report.rb adds these files up. This comes before the library is
  # loaded, and the first at_exit runs last.
  if (dir = ENV.fetch("WRANGLE_TEST_COVERAGE", nil))
    require "coverage"
    Coverage.start(lines: true, branches: true)
    at_exit do
      lib = File.expand_path("../lib", __dir__)
      result = Coverage.result.select { |file, _| file.start_with?(lib) }
      File.binwrite(File.join(dir, "#{Process.pid}-#{rand(1_000_000_000)}"), Marshal.dump(result))
    rescue SystemCallError
      nil # The tests are over, and their folder with them.
    end
  end

  # For tests that put a stand-in in place of every Mac program, so they say as much on any other system.
  if ENV["WRANGLE_TEST_AS_MAC"] == "1"
    require_relative "../lib/wrangle"
    Wrangle::VoiceCommand.define_singleton_method(:mac?) { true }
  end
end
