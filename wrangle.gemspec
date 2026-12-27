# frozen_string_literal: true

require_relative "lib/wrangle/version"

Gem::Specification.new do |spec|
  spec.name = "wrangle"
  spec.version = Wrangle::VERSION
  spec.authors = ["Eric Boehs"]
  spec.email = ["ericboehs@gmail.com"]

  spec.summary = "Computer use for AI agents: Safari, macOS apps, Linux apps and VMs."
  spec.description = <<~TEXT
    Wrangle shows an agent what is on a screen as numbered items, lets it act on one at a time, and
    reports what changed. It drives the Safari you are signed in to, macOS app windows, Chromium over
    DevTools, Linux apps through their accessibility interface, there or over ssh, a Hyprland desktop,
    and whole Linux or macOS VMs over VNC. It runs on macOS and, in part, Linux, and has no gem
    dependencies.
  TEXT
  spec.homepage = "https://github.com/ericboehs/wrangle"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.2"

  spec.metadata = {
    "homepage_uri" => spec.homepage,
    "changelog_uri" => "#{spec.homepage}/blob/main/CHANGELOG.md",
    "bug_tracker_uri" => "#{spec.homepage}/issues",
    "rubygems_mfa_required" => "true"
  }

  # The Agent Skill ships with the gem. It is the file that teaches an agent to drive the CLI rather
  # than write scripts against it, which is the whole point of installing this, and it is 4KB.
  spec.files = Dir["lib/**/*.rb", "lib/wrangle/*.jsonl", "lib/wrangle/js/*.js", "lib/wrangle/macos/*.swift",
                   "lib/wrangle/linux/*.py", "agent/extension.ts",
                   "voice/Package.swift", "voice/Package.resolved", "voice/Sources/**/*.swift",
                   "voice/Sources/CEcho/**/*.{h,cc,c,inc,ipp}",
                   "voice/Sources/CEcho/**/{AUTHORS,COPYING,LICENSE,PATENTS}",
                   "voice/Info.plist", "voice/*.entitlements",
                   "voice/*.icns", "voice/*.png",
                   "vnc/Package.swift", "vnc/Sources/**/*.swift",
                   "vnc/detector/detect.py", "vnc/detector/README.md", "vnc/grounder/README.md",
                   "vnc/grounder/serve.sh",
                   "exe/*", "skills/**/*.md", "README.md", "LICENSE.txt", "THIRD_PARTY_NOTICES.md",
                   "CHANGELOG.md"]
  spec.bindir = "exe"
  spec.executables = ["wrangle"]
  spec.require_paths = ["lib"]

  # No runtime dependencies. Everything Wrangle needs ships with Ruby.
end
