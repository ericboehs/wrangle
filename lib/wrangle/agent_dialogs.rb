# frozen_string_literal: true

require "json"

module Wrangle
  # For a dialog another process has on top of the screen: the agent never clicks in one whose owner is blocked, and
  # a password store's is not even in its picture. The Mac tool finds the dialog, so it gets the guard's lists.
  module AgentDialogs
    def self.owners
      ["--owners", JSON.generate(blocked: AgentGuard::BLOCKED, families: AgentGuard::BLOCKED_FAMILIES,
                                 hidden: AgentGuard::STORES)]
    end
  end
end
