# frozen_string_literal: true

require "open3"

module Wrangle
  # The page host in front, from the Mac tool's `--front-site`. Only known browsers are asked.
  module AgentSite
    # Routing must cover variants too; do not grant them the guard's permission to open addresses.
    EXTRA = %w[com.duckduckgo.macos.browser org.mozilla.nightly org.mozilla.firefoxdeveloperedition
               org.waterfox.waterfox io.gitlab.librewolf-community.librewolf net.imput.helium
               com.pushplaylabs.sidekick com.operasoftware.operagx com.operasoftware.operadeveloper
               com.operasoftware.operanext com.vivaldi.vivaldisnapshot].freeze
    BROWSER_APPS = /\A(?:browser|safari(?:\ technology\ preview)?|google\ chrome|chrome|chromium|firefox|
                     microsoft\ edge|brave(?:\ browser)?|arc|dia|vivaldi|opera(?:\ (?:gx|developer|next))?|
                     kagi|orion|zen(?:\ browser)?|duckduckgo|waterfox|librewolf|helium|sidekick)\z/ix

    module_function

    def browser?(app, bundle)
      id = bundle.to_s.downcase
      return BROWSER_APPS.match?(app.to_s.strip) if id.empty?

      (AgentGuard::BROWSERS + EXTRA).any? { id == _1 || id.start_with?("#{_1}.") }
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
