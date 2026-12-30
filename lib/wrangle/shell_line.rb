# frozen_string_literal: true

require "shellwords"

module Wrangle
  # No shell evaluation. Reject syntax Shellwords would discard or treat as literal, then check the
  # parsed program, subcommand and options. An unfamiliar form costs a question, not an execution.
  module ShellLine
    EDITORS = %w[vim nvim nano].freeze
    READ = %w[ls pwd whoami date uname hostname echo cat head tail wc sort grep rg cd tree du df file].freeze
    GIT = %w[status diff log show branch].freeze
    FLAGS = %w[-s -b -sb --short --branch --stat --name-only --name-status --oneline --cached --staged
               --graph --all --decorate --list -a -v -vv].freeze

    module_function

    # Shellwords splits arguments, not shell operators. Reject expansion, globbing and command
    # separators outside quotes; a quoted filename pattern is still a single literal argument.
    def literal?(line)
      return false unless line.ascii_only? && !line.match?(/[[:cntrl:]\\]/)

      quote = nil
      line.each_char do |char|
        if quote
          return false if quote == '"' && "$`!".include?(char)

          quote = nil if char == quote
        elsif ["'", '"'].include?(char)
          quote = char
        elsif !char.match?(%r{[ a-zA-Z0-9_./:,@+~-]})
          return false
        end
      end
      quote.nil?
    end

    def ordinary?(line)
      return false unless literal?(line)

      tool, *args = Shellwords.split(line)
      return false unless tool && line.lstrip.split.first == tool
      return args.empty? if EDITORS.include?(tool)
      return args == ["--version"] if %w[ruby python python3 node].include?(tool)
      return git?(args) if tool == "git"
      return find?(args) if tool == "find"
      return false unless READ.include?(tool)
      return args.empty? if %w[date hostname].include?(tool)
      return args.none? { _1.start_with?("-") } if %w[file sort rg].include?(tool)
      return args.all? { %w[-a -d -L].include?(_1) || !_1.start_with?("-") } if tool == "tree"

      true
    rescue ArgumentError
      false
    end

    def git?(args)
      subcommand, *rest = args
      GIT.include?(subcommand) && rest.all? do |arg|
        FLAGS.include?(arg) || arg.match?(/\A-\d+\z/) || (subcommand != "branch" && !arg.start_with?("-"))
      end
    end

    def find?(args)
      args.drop_while { !_1.start_with?("-") }.each_slice(2).all? do |flag, value|
        %w[-name -iname -type -maxdepth].include?(flag) && value && !value.start_with?("-")
      end
    end
  end
end
