# frozen_string_literal: true

require "json"
require "uri"

module Wrangle
  # A private, session-long snapshot. Bad permissions or a typo must never silently remove a routing constraint.
  class AgentModels
    ERROR = "Cannot use voice.json. Check the settings and make it a private file (chmod 600)."
    PICKER_ERROR = "Check agent.models in voice.json: use up to 9 provider/model entries with unique optional names."
    LIMIT = 32_768
    MODEL = %r{\A[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.:/-]+\z}
    SITE = /\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9-]+\z/i
    LISTS = %w[apps sites words].freeze

    class Unique < Hash
      def []=(key, value)
        raise DriverError, ERROR if key?(key)

        super
      end
    end

    def self.load(home = ENV.fetch("WRANGLE_HOME") { File.join(Dir.home, ".wrangle") })
      text = File.open(File.join(home, "voice.json"), File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |file|
        stat = file.stat
        raise DriverError, ERROR unless stat.file? && stat.owned? && stat.mode & 0o7777 == 0o600

        file.read(LIMIT + 1).to_s
      end
      raise DriverError, ERROR if text.bytesize > LIMIT

      new(JSON.parse(text, object_class: Unique, max_nesting: 6, allow_duplicate_key: false))
    rescue Errno::ENOENT
      new({})
    rescue SystemCallError, JSON::ParserError, ArgumentError
      raise DriverError, ERROR
    end

    attr_reader :model, :links, :app_aliases, :choices

    def initialize(config)
      keys(config, %w[agent links app_aliases])
      @links = named_values(config.fetch("links", {})) { https?(_1) }
      @app_aliases = named_values(config.fetch("app_aliases", {})) { Instant::APP.match?(_1) && !Instant::HOST.match?(_1) }
      agent = config.fetch("agent", {})
      keys(agent, %w[model models rules unknown_site])
      @model = model_name(agent, "model") if agent.key?("model")
      @unknown = model_name(agent, "unknown_site") if agent.key?("unknown_site")
      @rules = agent.fetch("rules", [])
      raise DriverError, ERROR unless @rules.is_a?(Array)

      @rules.each { check_rule(_1) }
      @choices = picker(agent.fetch("models", []))
      return if @unknown || @rules.none? { _1.key?("sites") }

      raise DriverError, "Add unknown_site to agent in voice.json for browsers whose address cannot be read."
    end

    def restricted? = site_rules? || @rules.any?

    def site_rules? = !@unknown.nil?

    def word_rules? = @rules.any? { _1.key?("words") }

    def match(front, words, site: nil)
      app, bundle = front
      names = [app, bundle].compact.map(&:unicode_normalize)
      words = words.unicode_normalize
      browser = site_rules? && site != :opening && AgentSite.browser?(app, bundle)
      site = (site || AgentSite.settled_site).to_s.downcase.delete_suffix(".") if browser
      @rules.each do |rule|
        return rule["model"] if matches_text?(rule, names, words)
        next unless browser

        return rule["model"] if rule.fetch("sites", []).any? do |host|
          site == host.downcase || site.end_with?(".#{host.downcase}")
        end
      end
      return unless browser && !SITE.match?(site)

      yield if block_given?
      @unknown
    end

    private

    def picker(entries)
      raise DriverError, PICKER_ERROR unless entries.is_a?(Array) && entries.size <= 9

      choices = {}
      entries.each do |entry|
        keys(entry, %w[name model])
        id = model_name(entry, "model")
        name = entry.fetch("name", id.split("/").last)
        raise DriverError, PICKER_ERROR unless name.is_a?(String) &&
                                               name.match?(/\A[\p{L}\p{N}_.:-]+(?: [\p{L}\p{N}_.:-]+)*\z/)

        choices[id] ||= name
      end
      [@model, *@rules.map { _1["model"] }, @unknown].compact.each { |id| choices[id] ||= id.split("/").last }
      unique_names(choices, entries)
    rescue DriverError
      raise DriverError, PICKER_ERROR
    end

    def unique_names(choices, entries)
      explicit = entries.filter_map { _1["model"] if _1.key?("name") }
      names = choices.values.map { _1.unicode_normalize.downcase }
      choices.each do |id, name|
        key = name.unicode_normalize.downcase
        next unless names.count(key) > 1 || ["automatic", "the automatic model"].include?(key)
        raise DriverError, PICKER_ERROR if explicit.include?(id)

        choices[id] = id
      end
      choices.freeze
    end

    def named_values(values)
      raise DriverError, ERROR unless values.is_a?(Hash)

      values.each_with_object({}) do |(name, value), result|
        unless name.is_a?(String) && name.match?(/\A[\p{L}\p{N}_-]+(?: [\p{L}\p{N}_-]+)*\z/) &&
               !result.key?(name.downcase) && value.is_a?(String) && !value.match?(/[[:cntrl:]]/) && yield(value)
          raise DriverError, ERROR
        end

        result[name.downcase] = value.freeze
      end.freeze
    end

    def https?(url)
      address = URI.parse(url)
      address.is_a?(URI::HTTPS) && !address.userinfo && SITE.match?(address.host.to_s)
    rescue URI::Error
      raise DriverError, ERROR
    end

    def matches_text?(rule, names, words)
      rule.fetch("apps", []).any? { |app| names.any? { app.unicode_normalize.casecmp?(_1) } } ||
        rule.fetch("words", []).any? do |word|
          /(?<![[:alnum:]_])#{Regexp.escape(word.unicode_normalize)}(?![[:alnum:]_])/i.match?(words)
        end
    end

    def keys(hash, allowed)
      raise DriverError, ERROR unless hash.is_a?(Hash) && (hash.keys - allowed).empty?
    end

    def model_name(hash, key)
      value = hash[key]
      raise DriverError, ERROR unless value.is_a?(String) && MODEL.match?(value)

      value
    end

    def check_rule(rule)
      keys(rule, LISTS + ["model"])
      model_name(rule, "model")
      lists = rule.keys & LISTS
      raise DriverError, ERROR if lists.empty?

      lists.each do |key|
        entries = rule[key]
        raise DriverError, ERROR unless entries.is_a?(Array) && entries.any?

        entries.each do |value|
          unless value.is_a?(String) && !value.empty? && value.strip == value && !value.match?(/[[:cntrl:]]/)
            raise DriverError, ERROR
          end
          raise DriverError, ERROR if key == "sites" && !SITE.match?(value)
        end
      end
    end
  end
end
