# frozen_string_literal: true

require "open3"
require "rbconfig"
require_relative "test_helper"

class LoadingTest < Minitest::Test
  LIB = File.expand_path("../lib", __dir__)

  def ruby(code)
    out, status = Open3.capture2e(RbConfig.ruby, "-I", LIB, "-e", code)
    assert status.success?, out
    out.split
  end

  # Autoloading leaves a constant that its file does not define unnoticed until someone needs it.
  def test_every_file_defines_the_constants_it_is_listed_under
    broken = ruby(<<~RUBY)
      require "wrangle"
      Wrangle.constants.each do |name|
        Wrangle.const_get(name)
      rescue NameError, LoadError => e
        puts name
      end
    RUBY
    assert_empty broken
  end

  # In any order, each file finds what it needs.
  def test_each_file_loads_first
    files = Dir[File.join(LIB, "wrangle", "*.rb")].map { |file| File.basename(file, ".rb") }
    files.each_slice((files.length / 8.0).ceil).map do |slice|
      Thread.new do
        slice.each { |file| ruby("require 'wrangle'; require 'wrangle/#{file}'") }
      end
    end.each(&:join)
  end

  def test_a_client_command_does_not_load_the_servers
    loaded = ruby(<<~RUBY)
      require "wrangle"
      Wrangle::SessionClient.new("/nowhere")
      Wrangle::VncTool
      puts $LOADED_FEATURES.grep(%r{lib/wrangle/}).map { File.basename(_1, ".rb") }
    RUBY
    assert_equal %w[errors session_client version vnc_tool], loaded.sort
  end
end
