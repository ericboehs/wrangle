# frozen_string_literal: true

require "rbconfig"

module Wrangle
  # Which system wrangle itself runs on. What it drives may be another one.
  module Platform
    module_function

    def linux? = RbConfig::CONFIG["host_os"].include?("linux")
  end
end
