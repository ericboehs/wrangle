# frozen_string_literal: true

require "open3"

module Wrangle
  # The page host in front, from the Mac tool's `--front-site`. Only known browsers are asked.
  module AgentSite
    # Routing must cover variants too; do not grant them the guard's permission to open addresses.
    EXTRA = %w[com.duckduckgo.macos.browser org.mozilla.nightly com.kagi.kagimacos org.waterfox.waterfox
               io.gitlab.librewolf-community.librewolf net.imput.helium com.pushplaylabs.sidekick].freeze
    BROWSER_APPS = /\A(?:browser|safari|google\ chrome|chrome|chromium|firefox|microsoft\ edge|brave|arc|dia|
                     vivaldi|opera|kagi|orion|zen|duckduckgo|waterfox|librewolf|helium|sidekick)(?:\s|$)/ix

    module_function

    def browser?(app, bundle)
      return true if bundle.to_s.downcase.start_with?(*AgentGuard::BROWSERS, *EXTRA)

      BROWSER_APPS.match?(app.to_s.strip)
    end

    # Retry only a live reading. Never replace a missing capture-time address with a later one.
    def settled_site
      site = front_site
      return site unless site.empty?

      sleep 0.12
      front_site
    end

    def front_site(mac: nil)
      out, _err, status = if mac
                            mac.call(["this-mac", "--front-site"])
                          else
                            Open3.capture3(VncTool.binary, "this-mac", "--front-site")
                          end
      return "" unless status&.success?

      host(out)
    rescue SystemCallError, DriverError
      ""
    end

    def host(text) = text.to_s.dup.force_encoding(Encoding::UTF_8).scrub.lines.first.to_s.strip.downcase

    def normalize(host) = host.to_s.strip.downcase.delete_prefix("www.").delete_suffix(".")

    def same_site?(saved, seen) = normalize(saved) == normalize(seen)

    def normalize_app(name) = name.to_s.downcase.delete_suffix(".app").squeeze(" ").strip

    def same_app?(saved_app, saved_bundle, front_app, front_bundle)
      if saved_bundle.to_s.empty? || front_bundle.to_s.empty?
        normalize_app(saved_app) == normalize_app(front_app)
      else
        normalize_app(saved_bundle) == normalize_app(front_bundle)
      end
    end
  end
end
