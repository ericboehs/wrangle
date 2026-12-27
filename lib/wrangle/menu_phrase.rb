# frozen_string_literal: true

module Wrangle
  # One command in the front app's own menu, never a cascade or a context menu.
  module MenuPhrase
    FORBIDDEN = /\b(?:services|quit|log[ -]?out|sign[ -]?out|shut down|restart|terminal)\b/i

    # "Choose blue from the menu" names none.
    NO_NAME = /\A(?:the|a|an|this|that|its|my|his|her|their|context|pop-?up|drop-?down)\z/i

    module_function

    def steps(part, alone:)
      words = part.sub(/(?<!\.)\.\z/, "")[/\Achoose\s+(.+)\z/i, 1] or return
      menu, item = words.match(/\A([^>]+?)\s*>\s*([^>]+)\z/)&.captures ||
                   words.match(/\A([^>]+?)\s+from (?:the )?([^>]+?) menu\z/i)&.captures&.reverse
      return if item.nil? || menu.match?(NO_NAME)

      menu, item = [menu, item].map { _1.strip.sub(/\A["“](.+)["”]\z/, '\1') }
      raise Instant::Never, "choose a menu item by itself" unless alone
      raise Instant::Never, "not an allowed app menu command" if forbidden?(menu, item)

      [{ "action" => "choose", "menu" => menu, "says" => item }]
    end

    # For a plain request too: don't launch an app or choose in one the guard excludes.
    def pin(argv, front: AgentGuard.front)
      guard = AgentGuard.new(front:, run: nil)
      raise Instant::Never, "cannot choose in this app" unless guard.menu_app?

      if (at = argv.index("--app"))
        raise Instant::Never, "that app is not in front" unless argv[at + 1].to_s.casecmp?(front.first)
      elsif (at = argv.index("--front"))
        argv[at, 1] = ["--app", front.first, "--require-front"]
      else
        raise Instant::Never, "choose needs --front or --app NAME"
      end
    end

    def forbidden?(menu, item)
      [menu, item].any? { _1.match?(/#{FORBIDDEN}|[[:cntrl:]"“”]|\A…?\z/) } || menu.match?(/\A(?:apple|)\z/i)
    end
  end
end
