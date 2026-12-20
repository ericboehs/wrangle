# frozen_string_literal: true

require "digest"

module Wrangle
  # Keeps secrets an agent can see on screen (an API key a site just created, a token in a settings
  # page) out of everything Wrangle hands back: observations, page text, act replies, the
  # accessibility tree, screenshots and logs. Each distinct value becomes a placeholder such as
  # `⟦secret 1 · 51 chars · sha 3f9a1c⟧`, and the value itself stays in this process, where
  # `copy_secret` can put it on the clipboard without the agent ever reading it.
  #
  # Detection is deliberately generous, because a missed key is a leak and a masked hash only costs a
  # lookup: known key formats, private keys and JWTs anywhere; long random-looking tokens anywhere;
  # and shorter or hex-only tokens when the text right before them names a key, token or secret.
  module Secrets
    KNOWN = Regexp.union(
      /-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----/,
      /\bsk-(?:ant-|proj-|svcacct-|admin-)?[A-Za-z0-9_-]{20,}/,
      /\b(?:sk|rk)_(?:live|test)_[A-Za-z0-9]{16,}/,
      /\bgh[pousr]_[A-Za-z0-9]{30,}/,
      /\bgithub_pat_[A-Za-z0-9_]{40,}/,
      /\bglpat-[A-Za-z0-9_-]{20,}/,
      /\bxox[abposr]-[A-Za-z0-9-]{10,}/,
      /\bAKIA[0-9A-Z]{16}\b/,
      /\bAIza[0-9A-Za-z_-]{35}\b/,
      /\bops_[A-Za-z0-9_-]{30,}/,
      /\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}/
    )
    TOKEN = /(?<![A-Za-z0-9_-])[A-Za-z0-9][A-Za-z0-9_-]{15,}(?![A-Za-z0-9_-])/
    LABEL = /(?:api[ _-]?key|access[ _-]?key|secret|token|password|passcode|credential|client[ _-]?id|bearer|auth)/i
    PLACEHOLDER = /⟦secret (\d+) · \d+ chars · sha [0-9a-f]{6}⟧/

    module_function

    # Every secret found in `text`, in order, without duplicates.
    def find(text)
      return [] unless text.is_a?(String) && text.length >= 16

      found = text.scan(KNOWN)
      text.to_enum(:scan, TOKEN).each do
        match = Regexp.last_match
        found << match[0] if secret_token?(match[0], text[[match.begin(0) - 40, 0].max...match.begin(0)])
      end
      found.uniq
    end

    # A token is a secret when it looks random, or when it follows a label and is merely key-like.
    def secret_token?(token, before)
      return false if token.match?(/\A[a-z]+(?:[-_][a-z]+)*\z/i) # words-and-dashes: a slug, not a key

      classes = [/[a-z]/, /[A-Z]/, /\d/].count { token.match?(_1) }
      # The label must sit on the same line, just before the token ("API key: …", "Token for CI: …").
      labelled = before.to_s.split("\n", -1).last.to_s.match?(/#{LABEL}[^\n]{0,20}\z/o)
      return true if labelled && token.length >= 16 && (classes >= 2 || token.match?(/\A[0-9a-f]{24,}\z/i))

      token.length >= 28 && classes == 3 && entropy(token) >= 3.5
    end

    # Shannon entropy in bits per character.
    def entropy(text)
      counts = text.each_char.tally.values
      counts.sum { |count| -(count.to_f / text.length) * Math.log2(count.to_f / text.length) }
    end

    # A copy of `data` with every secret replaced by its length alone, for places that keep no vault
    # (the audit log): nothing there is ever turned back into a value.
    def scrub(data)
      case data
      when String
        find(data).sort_by { -_1.length }.reduce(data) do |text, secret|
          text.gsub(secret, "⟦secret · #{secret.length} chars⟧")
        end
      when Array then data.map { scrub(_1) }
      when Hash then data.transform_values { scrub(_1) }
      else data
      end
    end

    # Placeholders and the values behind them, for one session.
    class Vault
      def initialize
        @handles = {}
        @values = []
      end

      def any? = @values.any?
      def values = @values.dup

      # A copy of `data` (a string, or hashes and arrays of them) with every secret replaced.
      def redact(data)
        case data
        when String then redact_string(data)
        when Array then data.map { redact(_1) }
        when Hash then data.transform_values { redact(_1) }
        else data
        end
      end

      def placeholder(value)
        handle = @handles[value] ||= (@values << value).length
        "⟦secret #{handle} · #{value.length} chars · sha #{Digest::SHA256.hexdigest(value)[0, 6]}⟧"
      end

      # The value for a handle ("1", "secret 1", or a whole placeholder), or nil.
      def value(handle)
        number = handle.to_s[PLACEHOLDER, 1] || handle.to_s[/\A\s*(?:secret\s*#?\s*)?(\d+)\s*\z/i, 1]
        number && @values[number.to_i - 1]
      end

      # What a caller may know about a handle without learning it.
      def receipt(handle)
        value = value(handle)
        value && { "handle" => @handles[value], "chars" => value.length,
                   "sha" => Digest::SHA256.hexdigest(value)[0, 6] }
      end

      private

      def redact_string(text)
        Secrets.find(text).sort_by { -_1.length }.reduce(text) do |result, secret|
          result.gsub(secret) { placeholder(secret) }
        end
      end
    end
  end
end
