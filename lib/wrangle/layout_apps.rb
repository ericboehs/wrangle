# frozen_string_literal: true

require "json"

module Wrangle
  # Voice supplies regular running applications. Only exact names can launch an app.
  class LayoutApps
    def initialize
      @running = JSON.parse(ENV.fetch("WRANGLE_VOICE_APPS", "[]"))
    end

    def known?(name)
      return true if @running.any? { _1.casecmp?(name) }

      folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                 File.join(Dir.home, "Applications"), "/System/Library/CoreServices"]
      !name.include?("/") && folders.any? { File.directory?(File.join(_1, "#{name}.app")) }
    end

    # A swallowed initial consonant can join the verb to the name. Require a long matching
    # consonant sequence, not just a similar prefix, and never choose among near neighbours.
    def sounding_like(words)
      text = words.downcase.sub(/\A(?:put |[phb](?:u|oo)[dt] ?)/, "")
      return if text == words.downcase || !text.match?(/\A[a-z]+(?: [a-z]+){0,2}\z/)

      heard = sounds(text)
      return if heard.size < 4

      choices = @running.select do |name|
        next unless name.match?(/\A[a-z ]+\z/i)

        actual = sounds(name.downcase)
        actual == heard || (actual.size == heard.size + 1 && actual.end_with?(heard))
      end
      choices.first if choices.one?
    end

    private

    def sounds(text)
      text.delete(" aeiouy").tr("cgkbdvz", "kkkptfs").squeeze
    end
  end
end
