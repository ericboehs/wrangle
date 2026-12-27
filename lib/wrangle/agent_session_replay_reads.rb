# frozen_string_literal: true

module Wrangle
  # Front and site reads for replay and request ends: in a thread, answering on the queue, never trusted past a limit.
  module AgentSessionReplayReads
    READ_TIMEOUT = 2

    def replay_read_values
      { front: Array(@front.call).map(&:to_s), site: AgentGuard.site.to_s }
    rescue StandardError
      nil
    end

    def replay_read(token)
      started = clock
      done = false
      Thread.new(token, started) do |tok, start|
        result = replay_read_values
        result = nil if clock - start > READ_TIMEOUT
        done = true
        @queue << [:replay_read, [tok, result]]
      end
      Thread.new(token) do |tok|
        sleep READ_TIMEOUT
        @queue << [:replay_read, [tok, nil]] unless done
      end
    end

    def replay_read_done(token, result)
      return unless @replay && @replay.read_token.equal?(token)

      @last_read = result ? [result[:front], result[:site]] : [[], ""]
      @replay.read_finished(token, result)
    end

    def replay_read_once(timeout)
      thread = Thread.new { replay_read_values }
      thread.join(timeout) ? thread.value : nil
    end

    def replay_takeover_blocked(reason = nil)
      return reason ? "The agent is not turned on: #{reason}" : "The agent is not turned on" if @replay_agent == false
      return "Agent timed out after #{@limit} seconds" if @request &&
                                                          (@request[:over] || @request[:used].to_f > @limit)
      return "The agent stopped" if @pi_gone
      return @pi_problem unless ensure_pi

      nil
    end

    def relay(io, kind)
      return super unless kind == :pi

      io.each_line { @queue << [kind, _1] }
      @pi_gone = true
      @queue << [:end]
      true
    rescue IOError
      @pi_gone = true
      @queue << [:end]
      true
    end
  end
end
