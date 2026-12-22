# frozen_string_literal: true

require "digest"
require "json"
require "time"
require "uri"

require_relative "apple_decider"
require_relative "decision_provider"
require_relative "jev"
require_relative "openai_decisions"
require_relative "provider_qualification"

module Wrangle
  # Explicit provider construction. There is deliberately no fallback between local, replay, or HTTP.
  class ProviderFactory
    def self.build(options)
      name = options.fetch("provider")
      model = model_for(name, options)
      transport = case name
                  when "replay" then replay(options)
                  when "jev" then jev(options, model)
                  when "apple" then AppleChoiceTransport.new
                  when "openai" then OpenAIDecisionsTransport.from_env(model:)
                  else raise ConfigurationError, "Unknown decision provider #{name.inspect}"
                  end
      DecisionProvider.new(transport:, capabilities: capabilities(name, model, options))
    end

    # Apple's on-device model answers with a choice but no probabilities, so it declares no
    # calibrated confidence and runs locally.
    def self.capabilities(name, model, options)
      {
        protocol: DecisionProvider::PROTOCOL,
        max_choices: Integer(options.fetch("provider_max_choices", 64)), confidence: name != "apple",
        hierarchical: true, mutation_qualified: qualified?(options, name, model),
        provider: name, model:, runtime: { "replay" => "ruby", "apple" => "local" }.fetch(name, "remote"),
        transport: { "replay" => "replay", "apple" => "local", "openai" => "https" }.fetch(name) do
          jev_transport(options)
        end
      }
    end
    private_class_method :capabilities

    def self.model_for(name, options)
      case name
      when "replay" then replay_model(options)
      when "apple" then AppleChoiceTransport::MODEL
      when "openai" then requested_model(options) || OpenAIDecisionsTransport::MODEL
      else requested_model(options) || Jev::DEFAULT_MODEL
      end
    end
    private_class_method :model_for

    def self.requested_model(options)
      requested = options["provider_model"].to_s
      requested.empty? ? nil : requested
    end
    private_class_method :requested_model

    def self.qualification_endpoint(options)
      return nil unless options.fetch("provider") == "jev"

      endpoint = options["provider_endpoint"] || ENV["JEV_ENDPOINT"] || Jev::DEFAULT_ENDPOINT
      URI.parse(endpoint).to_s
    rescue URI::InvalidURIError
      raise ConfigurationError, "Decision provider endpoint is invalid"
    end

    def self.replay_model(options)
      path = options["provider_trace"]
      raise ConfigurationError, "Replay provider requires --provider-trace" if path.to_s.empty?

      digest = Digest::SHA256.file(path).hexdigest
      requested = options["provider_model"]
      model = "recorded-sha256:#{digest}"
      raise ConfigurationError, "Replay provider model is bound to the trace digest" if requested && requested != model

      model
    rescue Errno::ENOENT => e
      raise ConfigurationError, "Could not load replay provider trace: #{e.class}"
    end
    private_class_method :replay_model

    def self.replay(options)
      path = options["provider_trace"]
      raise ConfigurationError, "Replay provider requires --provider-trace" if path.to_s.empty?

      ReplayChoiceTransport.load(path)
    rescue Errno::ENOENT, JSON::ParserError => e
      raise ConfigurationError, "Could not load replay provider trace: #{e.class}"
    end
    private_class_method :replay

    def self.jev(options, model)
      client = Jev.from_env(endpoint: options["provider_endpoint"], model:)
      JevChoiceTransport.new(client)
    end
    private_class_method :jev

    def self.jev_transport(options)
      endpoint = options["provider_endpoint"] || ENV["JEV_ENDPOINT"] || Jev::DEFAULT_ENDPOINT
      URI.parse(endpoint).scheme
    end
    private_class_method :jev_transport

    def self.qualified?(options, provider, model)
      path = options["provider_qualification"]
      return false if path.to_s.empty?

      report = JSON.parse(File.read(path, 64 * 1024))
      qualified_at = Time.iso8601(report.fetch("at"))
      age = Time.now.utc - qualified_at
      report["schema"] == ProviderQualification::REPORT_SCHEMA && report["qualified"] == true &&
        age.between?(0, ProviderQualification::REPORT_TTL) &&
        report["protocol"] == DecisionProvider::PROTOCOL && report["provider"] == provider &&
        report["model"] == model && report["suite_sha256"] == ProviderQualification.default_suite_digest &&
        qualification_endpoint_matches?(report, options, provider)
    rescue Errno::ENOENT, JSON::ParserError, KeyError, ArgumentError
      false
    end
    private_class_method :qualified?

    def self.qualification_endpoint_matches?(report, options, provider)
      provider != "jev" || report["endpoint"] == qualification_endpoint(options)
    end
    private_class_method :qualification_endpoint_matches?
  end
end
