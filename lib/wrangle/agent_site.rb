# frozen_string_literal: true

require "open3"

module Wrangle
  # The page host in front, from the Mac tool's `--front-site`. Only known browsers are asked.
  module AgentSite
    BROWSER_APPS = /\A(?:browser|safari|safari technology preview|google chrome|chrome|chromium|firefox|
                     microsoft edge|brave(?: browser)?|arc|dia|vivaldi|opera|kagi|zen)\z/ix

    module_function

    def browser?(app, bundle)
      return true if AgentGuard::BROWSERS.include?(bundle.to_s.downcase)

      BROWSER_APPS.match?(app.to_s.strip)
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
