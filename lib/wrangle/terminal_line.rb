# frozen_string_literal: true

require_relative "shell_line"
require_relative "clipboard_words"

module Wrangle
  # Terminal-specific parts of AgentGuard.
  module AgentTerminal
    TERMINALS = %w[terminal iterm iterm2 ghostty kitty alacritty wezterm warp rex hyper tabby
                   com.apple.terminal com.googlecode.iterm2 com.mitchellh.ghostty net.kovidgoyal.kitty
                   org.alacritty com.github.wez.wezterm dev.warp.warp-stable co.zeit.hyper org.tabby].freeze
    HOW = <<~TEXT.chomp
      In a terminal look at the prompt first. Ordinary commands run without a question; risky ones (deleting,
      overwriting, sudo, installs, git push and the like) ask. Type one line without a newline, then press Return in
      its own call. If the prompt line already has text, press ctrl+u first in a shell. For an unsaved Vim or Neovim
      draft start vim or nvim without a filename, check the new buffer. In Vim type ":set paste", press Return, then
      type "i"; in Neovim type "i" (multiline text is pasted as one bracketed paste). Check INSERT, then type the
      multiline text. Check indentation against the picture and correct it. ":w", ":q" and ":wq" are fine; ":!", ":w!",
      ":q!", ":e!", ":source", ":lua" and ":terminal" ask. Do not save or quit unless asked. In nano type into the new
      buffer directly. Cmd+` switches windows.
    TEXT

    private

    def terminal_line(step, app)
      return unless listed?(TERMINALS, *app)
      return unless %w[type key].include?(step["action"])

      @snapshot ||= (same?(*app) ? @input&.call : nil) || {}
      TerminalLine.new(@snapshot, @run&.terminal, @spoken, reader: @input)
    end

    def check_return(combo, app, bundle)
      *held, key = combo.split("+")
      unless @terminal
        ask("Return may send in #{app}") if key == "Return" && !return_ok?(app, bundle)
        return
      end
      if key == "Return" || (held.include?("ctrl") && %w[m j o].include?(key))
        @terminal_problem = @terminal.return_problem
        ask(@terminal_problem[:reason]) if @terminal_problem
      elsif combo == "ctrl+u" && @terminal.shell?
        nil
      elsif held.include?("ctrl") || clipboard_verb(combo) == :paste
        ask("#{combo} can run terminal input")
      end
    end
  end

  # Tracks what this run typed since its last Return in this terminal window. The screen text is the
  # observation; no cursor is needed, and the input line itself is what a question binds to.
  class TerminalLine
    SHELLS = %w[zsh bash sh dash ksh fish].freeze
    CHATS = %w[claude codex pi gemini].freeze
    EDITORS = %w[vim nvim nano view].freeze
    PROMPT = /([$%#>❯➜λ»])(?=\s|$)/
    MODE = /\b(?:INSERT|NORMAL|VISUAL|REPLACE|SELECT|COMMAND|TERMINAL)\b/
    MOTION = /\A\d*(?:[hjklwbeWBE0^$G]|gg|ge|g_|G|[fFtT].|%|\{|\}|[nN*#]|[;,])[hjklwbeWBE0^$G]?\z/

    def self.read
      text, status = Open3.capture2(VncTool.binary, "this-mac", "--terminal-input")
      status.success? ? JSON.parse(text) : {}
    rescue SystemCallError, JSON::ParserError
      {}
    end

    def initialize(input, previous, spoken, reader: nil)
      @input = input.is_a?(Hash) ? input : {}
      @previous = previous
      @spoken = spoken.to_s
      @reader = reader
      adopt(@input)
    end

    def token = @input["token"]
    def shell? = SHELLS.include?(@program) && !token.nil?
    def chat? = CHATS.include?(@program) && !token.nil?
    def inserting? = editor? && (@program == "nano" || (tracked_insert? && mode_allows_insert?))
    def bracket_paste?(text) = editor? && @program == "nvim" && inserting? && text.include?("\n")

    # Normal-mode text that runs immediately (dd, x) is asked about before it is typed. Insert keys,
    # command-line searches and motions do not ask; risky ex commands ask on Return.
    def normal_keys?(text)
      return false unless editor? && !inserting? && @program != "nano"
      return false if %w[i a o].include?(text) || text.start_with?(":", "/", "?") || text.match?(MOTION)

      true
    end

    def return_reason = return_problem&.fetch(:reason)

    def return_problem
      return unknown_problem("the line can't be read", typed, visible_tail) unless token

      return editor_problem if editor?
      return chat_problem if chat?
      return shell_problem if shell?

      unknown_problem("the program there isn't known", typed, visible_tail)
    end

    def after(step)
      return nil unless token
      return submitted if step["key"] == "Return"

      if step["action"] == "type"
        text = step.fetch("text")
        return editor_after_type(text) if editor?
        return shell_after_type(text) if shell?

        return dirty(text)
      end

      return editor_after_key(step["key"]) if editor?
      return shell_after_key(step["key"]) if shell?

      dirty
    end

    private

    def adopt(input)
      @input = input
      @text = input["text"].to_s
      @text = input["row"].to_s if @text.empty? && input["row"]
      @program = input["program"].to_s
      @session = input["session"].to_s
      @pid = input["pid"].to_s
      @parent = input["parent"].to_s
    end

    def typed = @previous&.fetch("typed", "").to_s
    def dirty?(previous = @previous) = previous.is_a?(Hash) && previous["dirty"] == true

    def negated? = @spoken.match?(ClipboardWords::NEGATION)
    def spoken_text = negated? ? nil : @spoken

    def editor?
      return false unless @previous.is_a?(Hash) && @previous["editor"] && token

      expected = @previous["editor"].to_s
      match = expected == @program || (expected == "view" && @program == "vim") ||
              (expected == "vim" && @program == "view")
      return false unless match
      return false unless @previous["session"] == @session

      if @previous["program"] == @program
        @previous["pid"] == @pid
      else
        shell = @previous["shell"].to_s
        !shell.empty? && (shell == @parent.to_s || shell == @pid.to_s)
      end
    end

    def tracked_insert?
      @previous.is_a?(Hash) && [true, "yes"].include?(@previous["insert"])
    end

    def mode_allows_insert?
      tail = content_lines(@text).last(3).join("\n")
      return true if tail.include?("INSERT")
      return false if tail.match?(MODE)

      true
    end

    def content_lines(text = @text)
      lines = text.split("\n", -1).map { _1.delete_suffix("\r") }
      lines.pop while lines.last && lines.last.strip.empty?
      lines.reject { status_line?(_1) }
    end

    def status_line?(line)
      s = line.strip
      return false if s.empty?

      s.match?(/\A\[[^\]]+\]\s+\d+:\S+/) ||
        s.match?(/\A\d+:\S+\*?\s+.*\d{1,2}:\d{2}/) ||
        s.match?(/\A\[[^\]]+\]\s+.*\d{1,2}:\d{2}/) ||
        s.match?(%r{.*\d{1,2}:\d{2}\s+\d{1,2}[-/][A-Za-z]{3}})
    end

    def prompt_match(line)
      line.match(PROMPT)
    end

    def prompt_parts(text = @text)
      lines = content_lines(text)
      idx = lines.rindex { !_1.strip.empty? }
      return nil unless idx

      line = lines[idx]
      m = prompt_match(line)
      return nil unless m

      [idx, line, line[m.end(0)..].to_s]
    end

    def prompt_clear?
      parts = prompt_parts
      return false unless parts

      rest = parts[2]
      left = rest.split(/ {2,}/, 2).first.to_s
      left.strip.empty?
    end

    def visible_input(text = @text)
      lines = content_lines(text)
      idx = lines.rindex { !_1.strip.empty? }
      return nil unless idx

      pidx = lines[0..idx].rindex { prompt_match(_1) }
      return nil unless pidx

      m = prompt_match(lines[pidx])
      rest = lines[pidx][m.end(0)..].to_s.lstrip
      (rest + (pidx < idx ? lines[(pidx + 1)..idx].join : "")).rstrip
    end

    def visible_tail(text = @text)
      lines = content_lines(text)
      idx = lines.rindex { !_1.strip.empty? }
      return "" unless idx

      visible_input(text) || lines[idx].to_s
    end

    def visible_matches?(line, want)
      return false if line.nil?

      want = want.rstrip
      return true if line == want

      # Behind it may stand a prompt at the right, a grey suggestion, or what the user typed: see #more_behind?.
      line.start_with?(want)
    end

    # A grey suggestion is not sent by Return, what the user added is, and the text alone does not tell them apart. So
    # the line needs no question only if it is harmless either way. A prompt at the right stands apart from it.
    def more_behind?
      behind = visible_input.to_s.delete_prefix(typed.rstrip)
      return false if behind.empty? || behind.match?(/\A {2,}[^;&|<>`$]*\z/)

      ShellLine.verdict(visible_input).kind != :ordinary
    end

    def typed_visible?(want, text = @text)
      content_lines(text).join.include?(want)
    end

    def unchanged?
      @previous.is_a?(Hash) && !dirty? && token && @previous["session"] == @session &&
        @previous["program"] == @program && @previous["pid"] == @pid
    end

    def known?
      unchanged? && shell? && !typed.empty? && typed_visible?(typed) && visible_matches?(visible_input, typed)
    end

    def refresh_after_delay
      return unless @reader && !@refreshed
      return if @refreshed

      @refreshed = true
      sleep 0.3
      fresh = @reader.call
      adopt(fresh) if fresh.is_a?(Hash) && !fresh.empty?
    end

    # rubocop:disable Metrics/AbcSize
    def shell_problem
      return unknown_problem("the line can't be read", typed, visible_tail) if dirty?
      return nil if typed.empty? && prompt_clear?

      return unknown_problem("the line can't be read", "", visible_tail) if typed.empty?

      unless typed_visible?(typed)
        refresh_after_delay
        return unknown_problem("the text isn't on the screen", typed, visible_tail) unless typed_visible?(typed)
      end
      return unknown_problem("the line can't be read", typed, visible_tail) unless known?

      if negated?
        return { reason: "you said not to run it", line: typed, unknown: false,
                 typed: typed, visible: visible_input.to_s }
      end

      return unknown_problem("there is more on the line", typed, visible_tail) if more_behind?

      verdict = ShellLine.verdict(typed, spoken: spoken_text)
      return nil if verdict.kind == :ordinary
      return nil if verdict.kind == :unknown && ShellLine.named?(verdict.program, spoken_text)

      { reason: verdict.reason || "it needs your yes", line: typed, unknown: false,
        typed: typed, visible: visible_input.to_s }
    end

    # rubocop:enable Metrics/AbcSize

    def chat_problem
      if @spoken.lines.last.to_s.strip.match?(/\A(?:please )?send (?:this(?: message)?|it|the message)[.!]?\z/i)
        return nil
      end

      unknown_problem("it would send a message to the chat", typed, visible_tail)
    end

    def editor_problem
      return nil if @program == "nano" || inserting?

      return nil if typed.empty?

      if typed.start_with?(":")
        verdict = editor_command_verdict(typed)
        return nil if verdict == :safe

        return { reason: verdict, line: typed, unknown: false, typed: typed, visible: visible_tail }
      end
      return nil if typed.start_with?("/", "?")

      return nil if typed.match?(MOTION)

      unknown_problem("it runs an editor command", typed, visible_tail)
    end

    def editor_command_verdict(text)
      cmd = text.delete_prefix(":")
      return "it runs a shell command" if cmd.match?(/\A!|\A(?:terminal|sh|shell)\b|\Ar\s*!/)
      return "it overwrites the file" if cmd.match?(/\A(?:w|wq|x)!/)
      return "it discards changes" if cmd.match?(/\A(?:q|e|wq)!/)
      return "it deletes the buffer" if cmd.match?(/\A%?d\b|\A%d/)
      return "it runs a file" if cmd.match?(/\A(?:source|so)\b/)
      return "it runs code" if cmd.match?(/\Alua\b/)
      return :safe if cmd.match?(/\A(?:w|q|wq)\z/)
      return :safe if cmd.match?(/\A(?:w|wq)\s+[^\s!|&;<>$`"'\\]+\z/)
      return :safe if cmd.match?(/\Aset(?:local)?\s+(?:paste|nopaste)\z/)

      "it runs an editor command"
    end

    def unknown_problem(reason, was_typed, visible)
      { reason: reason, line: nil, unknown: true, typed: was_typed.to_s, visible: visible.to_s }
    end

    def state(extra = {})
      { "session" => @session, "program" => @program, "pid" => @pid }.merge(extra)
    end

    def dirty(was_typed = typed)
      state("dirty" => true, "typed" => was_typed.to_s)
    end

    def shell_after_type(text)
      if typed.empty?
        return dirty(text) unless prompt_clear?

        return state("typed" => text)
      end
      return dirty(typed + text) unless known?

      state("typed" => typed + text)
    end

    def shell_after_key(key)
      return state("typed" => "") if key == "ctrl+u"

      dirty
    end

    def editor_state(extra = {})
      base = { "session" => @session, "program" => @program, "pid" => @pid,
               "editor" => @previous&.fetch("editor", @program) || @program,
               "shell" => @previous&.fetch("shell", @parent) || @parent,
               "insert" => inserting? }
      base["paste"] = @previous&.fetch("paste", false) if @previous
      base.merge(extra)
    end

    def editor_after_type(text)
      return editor_state("insert" => true) if @program == "nano" || inserting?

      return editor_state("insert" => true, "typed" => "") if %w[i a o].include?(text)
      return editor_state("insert" => false, "typed" => text) if text.start_with?(":", "/", "?")
      return editor_state("insert" => false, "typed" => "") if text.match?(MOTION)

      dirty(text)
    end

    def editor_after_key(key)
      return editor_state("insert" => false, "typed" => "") if key == "Escape"
      return editor_state("typed" => "") if %w[Up Down Left Right Home End Page_Up Page_Down].include?(key)

      dirty
    end

    def submitted
      return editor_submitted if editor?

      return shell_submitted if shell?

      state("typed" => "")
    end

    def shell_submitted
      line = typed
      first = line.to_s.split.first.to_s
      if !dirty? && ShellLine::EDITORS.include?(first) && ShellLine.ordinary?(line)
        return state("typed" => "", "editor" => first, "shell" => @pid, "insert" => false, "paste" => false)
      end

      state("typed" => "")
    end

    def editor_submitted
      return editor_state("insert" => true, "typed" => "") if @program == "nano" || inserting?

      text = typed
      paste = @previous&.fetch("paste", false)
      if text == ":set paste"
        paste = true
      elsif text == ":set nopaste"
        paste = false
      end
      editor_state("insert" => false, "typed" => "", "paste" => paste)
    end
  end
end
