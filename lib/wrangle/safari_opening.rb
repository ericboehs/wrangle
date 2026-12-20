# frozen_string_literal: true

module Wrangle
  # How a Safari session comes to hold its page, and how it lets go: a window it opens (dedicated), a
  # window the user hands over (attach), or a tab it opens in a window another Wrangle session opened
  # (tab), for a lookup beside the page that session drives.
  module SafariOpening
    private

    def mode_for(in_window)
      if @attaching then "attach"
      elsif in_window then "tab"
      else "dedicated"
      end
    end

    # A window or tab this session opened, which it may navigate and rebind; a handed-over tab is not.
    def own_page? = %w[dedicated tab].include?(@mode)

    def open_scope(url, window_id, in_window, placement, restore_focus, load_timeout)
      display, bounds = placement
      return attach_window(window_id, url, display, bounds) if @attaching
      return open_tab(url, in_window, load_timeout) if in_window

      open_window(url, display, bounds, restore_focus, load_timeout)
    end

    def open_window(url, display, bounds, restore_focus, load_timeout)
      # The reply can take the window wait and the page wait together. Giving up sooner abandons a
      # window the bridge is about to hand back, and no session would ever own or close it.
      @bridge.request("open", url: url, display: display, bounds: bounds, restore_focus: restore_focus,
                              load_timeout: load_timeout,
                              timeout: load_timeout + Safari::NEW_WINDOW_SECONDS + Safari::OPEN_SLACK_SECONDS)
    end

    # Registered before the tab exists, so the window's own session never sees an unaccounted tab.
    def open_tab(url, window_id, load_timeout)
      @tab_record = TabRegistry.register(window_id)
      @bridge.request("open_tab", url: url, window_id: window_id, load_timeout: load_timeout,
                                  timeout: load_timeout + Safari::OPEN_SLACK_SECONDS)
    end

    # The window's other Wrangle tabs, for the bridge's owned-window check.
    def extra_tabs = own_page? && @window_id ? TabRegistry.count(@window_id) : 0

    def attach_window(window_id, url, display, bounds)
      info = @bridge.request("attach", window_id: window_id, url: url)
      @bridge.request("bounds", window_id: info["window_id"], display: display, bounds: bounds) if display || bounds
      info
    end

    # A window session closes its window; a tab session closes only its tab, and only after the tab
    # proves it still holds the document this session bound (the epoch), so it never closes a tab
    # that has become someone else's.
    def close_owned
      return @bridge.request("close", window_id: @window_id, owned: true) unless @mode == "tab"
      return unless @epoch && page_request({ "op" => "marker" })["status"] == "ok"

      @bridge.request("close_tab", scope: scope, owned: true)
    end

    # Unregistered only after the tab is gone (or never opened), for the same reason.
    def forget_tab
      TabRegistry.unregister(@tab_record)
      @tab_record = nil
    end
  end
end
