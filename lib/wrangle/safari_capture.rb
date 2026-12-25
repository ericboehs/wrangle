# frozen_string_literal: true

module Wrangle
  # Reading a page whole and photographing its window. Neither changes the page, and both are held
  # to the same scope as everything else: the window, the tab, and the document the session holds.
  module SafariCapture
    # The whole page's text, a page of it at a time, through open shadow roots and same-origin
    # frames. A read, so it is guarded by the epoch like an observation is.
    def read(offset: 0, limit: Safari::READ_LIMIT)
      ensure_open
      unless offset.is_a?(Integer) && !offset.negative? && limit.is_a?(Integer) && limit.positive?
        raise ArgumentError, "read needs a non-negative offset and a positive limit"
      end

      refuse_while_asked
      result = page_request({ "op" => "read", "offset" => offset, "limit" => [limit, 200_000].min })
      if result["status"] == "epoch_lost"
        observe # Rebinds a document this session may follow, and ends one it may not.
        result = page_request({ "op" => "read", "offset" => offset, "limit" => [limit, 200_000].min })
      end
      raise StalePage, "The scoped Safari page is still loading" unless result["status"] == "ok"
      unless result["text"].is_a?(String) && result["total"].is_a?(Integer)
        raise BridgeError, "The scoped Safari page returned an incomplete read"
      end

      result.slice("url", "title", "offset", "total", "text")
    end

    def colors(node)
      ensure_open
      result = page_request({ "op" => "colors", "node" => node })
      raise StalePage, "The control changed; observe again" unless result["status"] == "ok"

      result.fetch("colors")
    end

    # Where each of `values` is drawn on the page, in viewport CSS pixels ({index,x,y,w,h}).
    def secret_rects(values)
      ensure_open
      return [] if values.empty?

      result = page_request({ "op" => "secret_rects", "values" => values })
      result["status"] == "ok" ? Array(result["rects"]) : []
    end

    # Save a PNG of the scoped window, or of the automation tab when the backend owns one. Nothing
    # is read from the page; the bridge checks the scope first, as it does before any mutation.
    def screenshot(path)
      ensure_open
      raise ArgumentError, "screenshot needs a path" unless path.is_a?(String) && !path.empty?

      # What is secret on a page can't be found and hidden while the page can't be read.
      refuse_while_asked
      raise Unsupported, "This backend cannot take screenshots" unless @bridge.respond_to?(:screenshot)

      @bridge.screenshot(scope, File.expand_path(path))
    rescue BridgeCallError => e
      poison(ScopeLost.new(e.message)) if e.scope?
      raise
    end
  end
end
