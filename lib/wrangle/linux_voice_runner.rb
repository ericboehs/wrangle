# frozen_string_literal: true

require "open3"

module Wrangle
  # Runs `wrangle do` for the panel; one run at a time, which Stop ends.
  class LinuxVoiceRunner
    def initialize(ruby: RbConfig.ruby, exe: LinuxVoiceCommand::EXE)
      @ruby = ruby
      @exe = exe
      @pid = nil
    end

    def call(args, expected: nil)
      env = expected ? { "WRANGLE_VOICE_EXPECTED_BATCH" => expected } : {}
      Open3.popen2e(env, @ruby, @exe, "do", *args, in: File::NULL) do |_, output, thread|
        @pid = thread.pid
        said = output.read.force_encoding(Encoding::UTF_8).scrub.strip
        status = thread.value.exitstatus || 1
        # The tool that acts calls its caller a terminal; here the permission belongs to this app.
        [status.zero? ? said : said.gsub("this terminal", "Wrangle Voice"), status]
      end
    ensure
      @pid = nil
    end

    # TERM first: the tool lets go of any key or button it holds.
    def stop
      pid = @pid or return
      Process.kill("TERM", pid)
      Thread.new do
        sleep 2
        Process.kill("KILL", pid)
      rescue SystemCallError
        nil
      end
    rescue SystemCallError
      nil
    end
  end
end
