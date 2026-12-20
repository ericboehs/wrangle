# frozen_string_literal: true

module RelayPid
  def self.shim?(pid)
    pid.positive? && yield(pid).include?("relay_shim.rb")
  end
end
