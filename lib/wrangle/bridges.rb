# frozen_string_literal: true

require_relative "cdp_bridge"
require_relative "mcp_bridge"

module Wrangle
  # The transport a session drives. A fronted browser is opt-in, so the choice is made once, here,
  # and everything above it only ever sees the bridge interface: evaluate, request, running?, close.
  module Bridges
    module_function

    # nil means Apple Events against the running Safari. (On Linux the command line asks for cdp itself.)
    def for(options)
      case options["backend"].to_s
      when "mcp" then McpBridge.new
      when "cdp" then cdp(options)
      end
    end

    def cdp(options)
      endpoint = options["cdp"].to_s.strip
      raise ArgumentError, "The CDP backend needs an endpoint: pass --cdp or set WRANGLE_CDP" if endpoint.empty?

      CdpBridge.new(endpoint: endpoint)
    end
  end
end
