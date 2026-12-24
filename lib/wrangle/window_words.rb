# frozen_string_literal: true

module Wrangle
  # Where a window can go on this Mac, by the names Raycast gives the positions, as people say them: "put that on
  # the top half of my screen", "first two thirds", "maximize this window". The Mac tool knows each by the same name.
  module WindowWords
    VERB = /\A(?:put|move|snap|tile|send|make|resize|place|throw)\s+/
    OBJECT = /\A(?:(?:this|that|it|the|my)\s+)*(?:window\s+)?(?:(?:as|to|on|in|into|at)\s+)?(?:(?:the|my|a)\s+)?/
    TAIL = /(?:\s+(?:of|on)\s+(?:the|my)\s+screen|\s+(?:this|the)\s+window|\s+window)\z/
    # Spellings a recognizer or a person uses for the same thing.
    SAME = { "upper" => "top", "lower" => "bottom", "side" => "half",
             "1/2" => "half", "1/3" => "third", "2/3" => "two thirds", "1/4" => "quarter", "3/4" => "three fourths",
             "1/6" => "sixth", "2 thirds" => "two thirds", "3 quarters" => "three fourths",
             "3 fourths" => "three fourths", "three quarters" => "three fourths", "corner" => "quarter",
             "monitor" => "display", "fullscreen" => "full screen", "centre" => "center" }.freeze

    # What may be said => the name the Mac tool takes.
    NAMES = begin
      names = {}
      %w[left right top bottom center].each { names["#{_1} half"] = "#{_1}-half" }
      %w[top bottom].product(%w[left right]).each { |v, h| names["#{v} #{h} quarter"] = "#{v}-#{h}" }
      # "first third" and "left third" are one; "center" is a column, "middle third" the row between top and bottom.
      { "first" => "first", "left" => "first", "center" => "center", "last" => "last", "right" => "last" }
        .each do |said, to|
          names["#{said} third"] = "#{to}-third"
          names["#{said} two thirds"] = "#{to}-two-thirds"
          names["#{said} three fourths"] = "#{to}-three-fourths"
        end
      names["middle two thirds"] = "center-two-thirds"
      names["middle three fourths"] = "center-three-fourths"
      %w[top middle bottom].each { names["#{_1} third"] = "#{_1}-third" }
      %w[top bottom].each do |v|
        names["#{v} two thirds"] = "#{v}-two-thirds"
        names["#{v} three fourths"] = "#{v}-three-fourths"
        names["#{v} center two thirds"] = "#{v}-center-two-thirds"
        { "left" => "left", "center" => "center", "middle" => "center", "right" => "right" }
          .each { |said, to| names["#{v} #{said} sixth"] = "#{v}-#{to}-sixth" }
      end
      { "first" => "first", "second" => "second", "third" => "third", "fourth" => "last", "last" => "last" }
        .each do |said, to|
          %w[fourth quarter].each do |part|
            names["#{said} #{part}"] = "#{to}-fourth"
            names["top #{said} #{part}"] = "top-#{to}-fourth"
          end
        end
      names.merge(
        "maximize" => "full", "maximized" => "full", "fill the screen" => "full", "fill screen" => "full",
        "almost maximize" => "almost-full", "maximize height" => "max-height", "maximize width" => "max-width",
        "reasonable size" => "reasonable", "center" => "center", "centered" => "center",
        "full screen" => "fullscreen", "toggle full screen" => "fullscreen", "exit full screen" => "exit-fullscreen",
        "leave full screen" => "exit-fullscreen", "minimize" => "minimize", "restore" => "restore",
        "bigger" => "larger", "larger" => "larger", "smaller" => "smaller",
        "next display" => "next-display", "other display" => "next-display", "next screen" => "next-display",
        "other screen" => "next-display", "previous display" => "previous-display",
        "previous screen" => "previous-display"
      ).freeze
    end
    EDGE = /\A(?:move|send|push)\s+(?:(?:this|that|the)\s+)?window\s+(?:to\s+(?:the\s+)?)?(left|right|top|bottom)
            (?:\s+edge)?\z/x
    # "it" may be something in the app when it goes to the top or bottom, so only the sides count without "window".
    SIDE = /\A(move|send|push|put|snap|tile|throw)\s+(?:it|this|that|(?:(?:this|that|the)\s+)?window)\s+
            (?:(?:to|on)\s+(?:the\s+)?)?(left|right)\z/x
    SPACE = /\A(?:(?:switch|go|move)\s+(?:over\s+)?to\s+(?:the\s+)?)?(next|previous)\s+(?:space|desktop)\z/

    module_function

    # The step for a phrase (lower case), or nil when it is not about windows.
    def step(phrase)
      said = plain(phrase)
      if (space = said[SPACE, 1])
        return { "action" => "key", "key" => "ctrl+#{space == "next" ? "Right" : "Left"}", "wait" => 0.3 }
      end

      to = said[EDGE, 1]&.then { "move-#{_1}" } || side(said) || NAMES[core(said)]
      { "action" => "place", "to" => to } if to
    end

    # "Move it to the left" keeps its size; "put it on the left" is the left half.
    def side(said)
      verb, to = said.match(SIDE)&.captures
      return unless verb

      %w[move send push].include?(verb) ? "move-#{to}" : "#{to}-half"
    end

    def plain(phrase)
      said = phrase.delete_suffix("?").delete_suffix("!").tr("-", " ").squeeze(" ")
      SAME.reduce(said) { |done, (from, to)| done.gsub(%r{(?<![\w/])#{Regexp.escape(from)}(?![\w/])}, to) }
    end

    # The position left when the words around it are taken away.
    def core(said) = said.sub(VERB, "").sub(OBJECT, "").sub(TAIL, "")

    def describe(to)
      case to
      when "full" then "Maximize the window"
      when "fullscreen" then "Toggle full screen"
      when "exit-fullscreen" then "Leave full screen"
      when "minimize", "restore" then "#{to.capitalize} the window"
      else "Window: #{to.to_s.tr("-", " ")}"
      end
    end
  end
end
