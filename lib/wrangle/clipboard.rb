# frozen_string_literal: true

require "open3"

require_relative "errors"
require_relative "swift_tool"

module Wrangle
  # Copies a secret to the clipboard through macos/clipboard.swift: the value goes in on stdin, never
  # in an argument list, and the tool clears the clipboard after a while unless something else was
  # copied meanwhile. WRANGLE_CLIPBOARD_COMMAND replaces the tool (tests point it at a recorder).
  module Clipboard
    SOURCE = File.expand_path("macos/clipboard.swift", __dir__)
    CLEAR_AFTER = 60

    module_function

    def copy(value, clear_after: CLEAR_AFTER)
      command = ENV["WRANGLE_CLIPBOARD_COMMAND"] ? [ENV["WRANGLE_CLIPBOARD_COMMAND"]] : SwiftTool.command(SOURCE)
      # The wait thread reaps the tool when it exits after clearing.
      input, output, _waiter = Open3.popen2(*command, clear_after.to_i.to_s, pgroup: true)
      input.write(value)
      input.close
      # The tool says "copied" once the clipboard holds the value, then lingers to clear it later.
      line = output.gets
      raise BridgeError, "Could not copy to the clipboard" unless line&.strip == "copied"

      true
    ensure
      output&.close
    end
  end
end
