# frozen_string_literal: true

module Wrangle
  # Only the YouTube player's controls, never system sound or microphone settings.
  module VideoSound
    SWITCH = /\A(unmute|mute)(?: it| the video| youtube| the youtube video)?\z/
    LEVEL = /\A(?:turn\s(?:it|the\svideo|youtube|the\svolume)\s(up|down)|
              turn\s(up|down)\s(?:the\svolume|youtube|the\svideo)|
              (?:make\sit\s)?(louder|quieter))(?:\s(a\slittle|a\sbit|a\slot))?\z/x

    module_function

    def read(phrase)
      step = phrase.match?(/\b(?:video|youtube)\b/) ? { "app" => "YouTube" } : {}
      return [step.merge("action" => phrase[SWITCH, 1])] if SWITCH.match?(phrase)

      change = LEVEL.match(phrase) or return
      direction = change[1] || change[2] || change[3]
      amount = { nil => 20, "a lot" => 40 }.fetch(change[4], 10)
      amount = -amount if %w[down quieter].include?(direction)
      [step.merge("action" => "volume", "points" => amount)]
    end
  end
end
