# frozen_string_literal: true

require "open3"

module Wrangle
  # Runs `wrangle do` for the panel; one run at a time, which Stop ends.
  class LinuxVoiceRunner
    STOPPED = ["Stopped; nothing was sent", 1].freeze

    # grace: seconds between TERM and KILL.
    def initialize(ruby: RbConfig.ruby, exe: LinuxVoiceCommand::EXE, grace: 2, kill: Process.method(:kill))
      @ruby = ruby
      @exe = exe
      @grace = grace
      @kill = kill
      @lock = Mutex.new
      @pid = nil
      @waiter = nil
    end

    # live: whether the run is still wanted, asked once more just before it starts; a stop that came earlier,
    # while there was no process yet to end, is not lost.
    def call(args, expected: nil, live: -> { true })
      env = expected ? { "WRANGLE_VOICE_EXPECTED_BATCH" => expected } : {}
      input, output, waiter = @lock.synchronize do
        return STOPPED unless live.call

        Open3.popen2e(env, @ruby, @exe, "do", *args).tap { |_, _, thread| started(thread) }
      end
      input.close
      said = output.read.force_encoding(Encoding::UTF_8).scrub.strip
      status = waiter.value.exitstatus || 1
      # The tool that acts calls its caller a terminal; here the permission belongs to this app.
      [status.zero? ? said : said.gsub("this terminal", "Wrangle Voice"), status]
    ensure
      output&.close
      @lock.synchronize { @pid = nil }
    end

    # TERM first: the tool lets go of any key or button it holds. KILL later, only if it has not ended.
    def stop
      pid, waiter = @lock.synchronize { [@pid, @waiter] }
      return unless pid

      @kill.call("TERM", pid)
      Thread.new do
        sleep @grace
        @lock.synchronize { @kill.call("KILL", pid) if @pid == pid && waiter.alive? }
      rescue SystemCallError
        nil
      end
    rescue SystemCallError
      nil
    end

    private

    def started(thread)
      @pid = thread.pid
      @waiter = thread
    end
  end
end
