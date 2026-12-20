# frozen_string_literal: true

require "json"

require_relative "errors"
require_relative "macos_helper"
require_relative "swift_tool"

module Wrangle
  # Chooses with Apple's on-device model (macOS 27 Foundation Models), looking at the numbered
  # screenshot when there is one. Local, free, private, and kept warm between decisions.
  #
  # The model returns one offered key (a schema forbids anything else) but no probabilities, so the
  # answer is reported as certain and the provider declares that it has no calibrated confidence.
  class AppleChoiceTransport
    SOURCE = File.expand_path("macos/apple_decider.swift", __dir__)
    MODEL = "apple-foundation-on-device"
    TIMEOUT = 30

    def initialize(runner: nil, environment: ENV)
      safe = MacOSHelper::SAFE_ENV.to_h { |key| [key, environment[key]] }.compact
      @runner = runner || MacOSHelper::ServerRunner.new(command: SwiftTool.command(SOURCE), environment: safe,
                                                        timeout: TIMEOUT)
    end

    def call(request)
      question = request.fetch("question")
      criteria = question.fetch("criteria")
      payload = { "instructions" => question.fetch("instructions"), "state" => request.fetch("state"),
                  "criteria" => criteria }
      image = request["assets"]&.values&.first
      payload.merge!("image_base64" => image["data_base64"], "image_format" => image["format"]) if image
      reply = parse(@runner.call(JSON.generate(payload)).stdout)
      raise ProviderError, "Apple on-device model: #{reply["error"]}" unless reply["ok"] == true

      choice = reply.fetch("choice")
      raise ProviderError, "Apple on-device model chose outside the offer" unless criteria.key?(choice)

      { "answer" => { "choice" => choice, "confidence" => 1.0,
                      "probabilities" => criteria.keys.to_h { |key| [key, key == choice ? 1.0 : 0.0] } } }
    end

    def close = @runner.close

    private

    def parse(line)
      parsed = JSON.parse(line)
      raise ProviderError, "Apple on-device model returned something other than an object" unless parsed.is_a?(Hash)

      parsed
    rescue JSON::ParserError
      raise ProviderError, "Apple on-device model returned invalid JSON"
    end
  end
end
