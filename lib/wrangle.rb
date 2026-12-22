# frozen_string_literal: true

require_relative "wrangle/version"
require_relative "wrangle/errors"

# Computer use for AI agents: Safari, macOS apps, Linux apps and VMs.
#
# Wrangle drives an ordinary Safari window through Apple Events. There is no automation session and
# no extension, so the window stays a real one the user can see, keep, and take back at any moment.
module Wrangle
  # Every command is its own process, and most need two or three of these files, so each is loaded when
  # something first names its constant. foo_bar.rb defines FooBar; files that define anything else are listed.
  OTHER_NAMES = {
    AppleChoiceTransport: "apple_decider", Cdp: "cdp_bridge", CdpBridge: "cdp_bridge",
    ChoiceCheck: "skill_chooser", DecisionProvider: "decision_provider",
    JevChoiceTransport: "decision_provider", MacOSDriver: "macos_driver", MacOSHelper: "macos_helper",
    OpenAIBase: "openai_base", OpenAIDecisionsTransport: "openai_decisions",
    ReplayChoiceTransport: "decision_provider", SkillChooser: "skill_chooser", SkillSchema: "ui_skill",
    TartGuestDriver: "tart_guest_driver", TartGuestHelper: "tart_guest_driver", TartVM: "tart_guest_driver",
    UiSkill: "ui_skill"
  }.freeze
  private_constant :OTHER_NAMES

  names = Dir.children(File.join(__dir__, "wrangle")).filter_map { |file| file[/\A(\w+)\.rb\z/, 1] }
  (names - OTHER_NAMES.values - %w[errors version]).each do |name|
    autoload name.split("_").map(&:capitalize).join, File.join(__dir__, "wrangle", name)
  end
  OTHER_NAMES.each { |constant, file| autoload constant, File.join(__dir__, "wrangle", file) }

  # Everything at once, for a session server: it lives on while the gem may be upgraded under it, and must
  # not pick up half of the new version. Coverage runs need it too.
  def self.eager_load = Dir[File.join(__dir__, "wrangle", "*.rb")].each { |file| require file }
end
