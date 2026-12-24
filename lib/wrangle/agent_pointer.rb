# frozen_string_literal: true

require "open3"

module Wrangle
  # The user's mouse during one request of the agent, whose steps are programs of their own: `this-mac --keep-pointer`
  # notes where it is before the first step, keeps its cursor hidden while the blue pointer shows, and puts it back when
  # its stdin closes, which happens too if this program is killed. Without it each step puts the mouse back itself.
  # Part of AgentBroker.
  module AgentPointer
    # Tells the Mac tool that the mouse goes back later. Set here alone, for the tools of a request.
    KEPT = "WRANGLE_POINTER_KEPT"
    # Seconds it has to start, and to put the mouse back.
    PATIENCE = 1

    private

    def keep_pointer
      return unless @pointer.nil?

      # Tried once a request.
      @pointer = false
      # In a group of its own: a stop ends the tool first, then this.
      input, output, child = Open3.popen2(VncTool.binary, "this-mac", "--keep-pointer", pgroup: true, err: File::NULL)
      @pointer = [input, output, child]
      return if output.wait_readable(PATIENCE) && output.gets == "ready\n"

      release_pointer
      @pointer = false
    rescue SystemCallError, DriverError
      nil
    end

    # The mouse goes back when nothing uses it any more.
    def end_steps
      end_tool
      release_pointer
    end

    # Returns once the mouse is back and its cursor shows.
    def release_pointer
      input, output, child = @pointer
      @pointer = nil
      return unless child

      input.close
      Process.kill("KILL", child.pid) unless child.join(PATIENCE)
      child.join
      output.close
    rescue SystemCallError
      nil
    end
  end
end
