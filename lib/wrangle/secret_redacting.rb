# frozen_string_literal: true

require "delegate"

require_relative "secrets"

module Wrangle
  # Wraps a decision provider or planner so the models behind it see secrets only as placeholders:
  # the page or window state, the criteria and observations it is asked about are redacted through
  # the session's vault. Choices still map back by their keys and numbers, which are left alone, as
  # are images (already masked) and the user's own literal text values.
  class SecretRedacting < SimpleDelegator
    REDACTED = %i[state criteria observation history leg questions].freeze
    METHODS = %i[choose plan plan_steps rescue ask].freeze

    def self.wrap(target, vault)
      target.nil? || target.is_a?(SecretRedacting) ? target : new(target, vault)
    end

    def initialize(target, vault)
      super(target)
      @vault = vault
    end

    METHODS.each do |name|
      define_method(name) do |*args, **keywords, &block|
        cleaned = keywords.to_h { |key, value| [key, REDACTED.include?(key) ? @vault.redact(value) : value] }
        __getobj__.public_send(name, *args, **cleaned, &block)
      end
    end
  end
end
