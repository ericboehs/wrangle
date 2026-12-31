# frozen_string_literal: true

module Wrangle
  # What a click of the agent's picks in an open menu. The Mac tool reports the item as a reason to ask, in a fixed form
  # (OpenMenu.reason in vnc/Sources/VNCCore/OpenMenu.swift). Only here is it held against what the user said, which
  # goes to no other program: a reason their own words answer is waived without a question. Part of AgentGuard.
  module AgentMenus
    # For the agent's instructions.
    HOW = <<~TEXT.chomp
      If a button can't be clicked, the menu bar is hidden, or only a menu has the command, use choose File > New Note
      (or choose New Note from the File menu) with exact names in a call by itself. Look at the window afterwards.
      After “what is under the pointer changed” twice on the same control, use its menu command or the app's usual
      shortcut instead (cmd+n in Notes). Never claim an action succeeded unless you verified it.
      To use the menu of something, right click "words" on it in an act call of its own, look, then click the item
      by its exact words. Pick only what the user asked for: they are asked about an item they did not name. In a menu
      of the Mac the only key is escape, which closes it; a page's own menu gets no keys.
    TEXT
    NAME = /"(?:[^"\\]|\\.)*"/
    PICK = /\Ait picks (?<path>#{NAME}(?: > #{NAME})*) in a menu \(#\h{6}\)\z/
    # Asked about also when named, on top of RISK and LABELS: these send, or run what nothing checks.
    ALWAYS = /\b(?:move\s+to\s+(?:the\s+)?(?:trash|bin)|eject|shar(?:e|ing)|services?|(?:re-?)?send|junk|spam|block|
                 report|log\s*off|terminate|kill|drop|wipe|destroy|revoke|leave|run|scripts?|terminal)\b/ix
    IN_FINDER = /\b(?:open|get\s+info)\b/i

    # Whether the user's own words name the very item this reason is about.
    def names_pick?(reason, checked)
      path = reason[PICK, :path]&.scan(NAME)&.map { _1[1..-2] }
      # A name with a backslash held a quote or a hidden character.
      return false if path.nil? || path.any? { _1.include?("\\") }
      # Also as a whole: Move To > Bin.
      return false if [*path, path.join(" ")].any? { risky_item?(_1, checked) }

      # "move it to work" names Move To > Work as a whole.
      *above, item = path
      whole = above.any? && MenuWords.name?(path.join(" "), @spoken)
      (whole || above.all? { MenuWords.name?(_1, @spoken) }) &&
        clipboard_item(item, checked) { whole || MenuWords.name?(item, @spoken) }
    end

    # A plain voice command uses the same exclusions, even though it isn't an agent run.
    def menu_app? = !@front.empty? && !blocked?(@front, @bundle) && !listed?(self.class::TERMINALS, @front, @bundle)

    private

    def forbidden_shortcut?(combo, app, bundle)
      notes = bundle.to_s.empty? ? normalize(app) == "notes" : normalize(bundle) == "com.apple.notes"
      never_key?(combo) && !(combo == "super+n" && notes)
    end

    def check_target(step, app, bundle)
      check_click(step, finder?(app, bundle))
      check_ai_click(step, app, bundle)
      if listed?(self.class::TERMINALS, app, bundle)
        ask("this menu command in the terminal may run input") if step["action"] == "choose"
        ask("this can run terminal input") if @run&.menu || step["says"].match?(/\b(?:paste|run|execute)\b/i)
      end
      return unless step["action"] == "choose"

      refuse("close the right-click menu first") if @run&.menu
      label = step["says"]
      refuse("no address bar, new tabs or windows in browsers") if browser_command?(label, app, bundle)
      ask("this menu command needs your yes") if !@recovery && [step["menu"], label].any? { _1.match?(ALWAYS) }
    end

    def browser_command?(label, app, bundle)
      browser = self.class::BROWSERS.include?(normalize(bundle)) ||
                app.match?(/safari|chrome|firefox|browser|chromium/i)
      browser && label.match?(/\b(?:new .*?(?:tab|window)|open location|address bar|reopen .*(?:tab|window)s?)\b/i)
    end

    def risky_item?(name, checked)
      name.match?(/#{self.class::RISK}/i) || name.match?(self.class::LABELS) || name.match?(ALWAYS) ||
        (finder?(checked.app, checked.bundle) && name.match?(IN_FINDER)) ||
        (listed?(self.class::AI_APPS, checked.app, checked.bundle) && name.match?(self.class::AI_APPROVALS))
    end

    # Copy, cut and paste go by the rule for their keys. "Copy Link" must be named whole as well.
    def clipboard_item(item, checked)
      verb = item[/\A\W*(cut|copy|paste)\b/i, 1]&.downcase&.to_sym
      return yield unless verb
      return false unless ClipboardWords.asked?(verb, @spoken)
      # As for the keys: after select all these replace everything.
      return false if checked.selected && checked.selected != "text" && verb != :copy

      MenuWords.words(item) == [verb.to_s] || yield
    end
  end

  # Whether a request names an item of a menu: "right click on Rose and close the session" names "Close Session". What
  # this misses costs one yes, so it takes only the whole name, word by word.
  module MenuWords
    # Said or left out as it comes: "close this session", "open it in a new tab".
    SMALL = %w[the a an this that these those my it them].freeze
    # Alone these are in too many sentences: "close the session" does not name "Close", but "close it" does.
    EVERYDAY = %w[open close show hide view new edit more get go add back find save move mark set make use turn select
                  look up down in out on off all other next done help info options stop start play run print].freeze
    LEAD = /\A#{ClipboardWords::LEAD}(?:(?:pick|select|choose)\s+)?/
    # What the right click itself is on is no item: "right click on Archive and close it".
    RIGHT_CLICK = /\bright[\s-]*click(?:s|ed|ing)?\b.*?(?=\b(?:and|then)\b|[,.;:!?\n]|\z)/

    module_function

    def name?(item, spoken)
      name = words(item)
      said = spoken.to_s.unicode_normalize(:nfkc).downcase
      return false if name.empty? || said.match?(ClipboardWords::NEGATION)

      # A correction, said on a line of its own, takes the place of what was said before.
      commands(said.lines.last.to_s).any? { command?(name, _1) }
    end

    def words(text)
      text.to_s.unicode_normalize(:nfkc).downcase.delete("'’").scan(/[[:alnum:]]+/) - SMALL
    end

    # Each thing asked for, from its verb on: "rename it before I close the session" asks for one thing, and
    # "is there a close session option" for none.
    def commands(said)
      said.gsub(RIGHT_CLICK, " ").split(/[,.;:!?\n]+/).map(&:strip).grep_v(ClipboardWords::QUESTION)
          .flat_map { _1.split(ClipboardWords::JOINT) }.map { _1.strip.sub(LEAD, "") }
    end

    # The command begins with the name. An everyday word is one only when nothing else is said to be opened or closed.
    def command?(name, said)
      return words(said).first(name.size) == name unless name.one? && EVERYDAY.include?(name.first)

      said.match?(/\A#{name.first}(?:\s+(?:it|them|this|that))?(?:\s+(?:please|now|for\s+me))*\s*\z/)
    end
  end
end
