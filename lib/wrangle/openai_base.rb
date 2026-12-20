# frozen_string_literal: true

require "uri"

module Wrangle
  # Where OpenAI requests go. Normally api.openai.com; WRANGLE_OPENAI_BASE may point them at a
  # loopback relay (bench/openai-relay) that adds the real key on the host, so a VM run carries no
  # key. Only https://api.openai.com or a loopback http address are accepted, so a typo can never
  # send a bearer token anywhere else.
  module OpenAIBase
    DEFAULT = "https://api.openai.com"
    LOOPBACK = %r{\Ahttp://(?:127\.0\.0\.1|localhost):\d{2,5}\z}

    module_function

    def url(path, env: ENV)
      base = env.fetch("WRANGLE_OPENAI_BASE", DEFAULT).to_s.chomp("/")
      raise ConfigurationError, "WRANGLE_OPENAI_BASE must be #{DEFAULT} or a loopback http address" unless
        base == DEFAULT || base.match?(LOOPBACK)

      "#{base}#{path}"
    end
  end
end
