# frozen_string_literal: true

require "digest"
require "json"

require_relative "desktop_policy"
require_relative "errors"
require_relative "observation"

module Wrangle
  # Normalizes a driver's hierarchical AX snapshot without throwing away its progressive structure.
  class DesktopObservation
    TEXT_ROLES = %w[textfield textarea searchfield combobox].freeze
    TOGGLE_ROLES = %w[checkbox switch radiobutton].freeze
    WINDOW_CONTROL = /\A(?:close|close window|close all|quit(?: .*)?|minimize|zoom|full ?screen)\z/i
    VISIBLE_TEXT_CHARS = 500

    attr_reader :state

    class << self
      # Provider and result evidence includes non-actionable text as well as controls. Returning only
      # candidates made read-only tasks impossible to prove and allowed DONE without seeing the fact.
      def evidence_items(observation)
        items = []
        seen = {}
        collect_evidence(observation["tree"], items, seen) if observation["tree"].is_a?(Hash)
        Array(observation["candidates"]).each do |candidate|
          add_evidence(items, seen, candidate.slice("role", "label", "value", "states"))
        end
        items
      end

      # An action is addressable only by the semantic fields exposed to the provider. Opaque AX refs,
      # paths, and target keys must never break a tie the provider cannot see.
      def action_descriptor(candidate, operation)
        {
          "operation" => operation.to_s, "role" => candidate["role"].to_s,
          "label" => bounded_visible(candidate["label"].to_s),
          "value" => bounded_visible(scalar_value(candidate["value"])),
          "states" => Array(candidate["states"]).map(&:to_s).uniq.sort
        }.compact
      end

      def action_ambiguities(candidates)
        entries = action_entries(candidates)
        counts = entries.tally
        seen = {}
        entries.filter_map do |descriptor|
          next unless counts[descriptor] > 1
          next if seen[descriptor]

          seen[descriptor] = true
          descriptor.merge("matches" => counts[descriptor])
        end
      end

      def action_unambiguous?(candidates, candidate, operation)
        wanted = action_descriptor(candidate, operation)
        Array(candidates).one? do |possible|
          Array(possible["operations"]).map(&:to_s).uniq.include?(operation.to_s) &&
            action_descriptor(possible, operation) == wanted
        end
      end

      # Whether the view may back an action: everything was read, or all that is missing is rows a list
      # has scrolled away. Listed rows are then bound to their identity (`row_id`), here and in the helper.
      def actionable?(observation)
        coverage = observation["coverage"] || {}
        !coverage["truncated"] || coverage["only_rows_off_screen"].to_i.positive?
      end

      # The approval rule that covers an action, or nil. A rule names a label, and in a view with rows off
      # screen a row that is not listed may carry the same one, so there it covers nothing: such an
      # action (on a row, or on the row just selected) needs approval for the ref that was shown.
      def approval_rule(observation, rules, action)
        return nil if observation&.dig("coverage", "only_rows_off_screen")

        DesktopPolicy.approval_rule(rules, action)
      end

      def reject_ambiguous_actions(candidates)
        ambiguities = action_ambiguities(candidates)
        ambiguous = ambiguities.to_h { |descriptor| [descriptor.except("matches"), true] }
        filtered = Array(candidates).filter_map do |candidate|
          operations = Array(candidate["operations"]).map(&:to_s).uniq.reject do |operation|
            ambiguous[action_descriptor(candidate, operation)]
          end
          candidate.merge("operations" => operations) unless operations.empty?
        end
        [filtered, ambiguities]
      end

      private

      def action_entries(candidates)
        Array(candidates).flat_map do |candidate|
          Array(candidate["operations"]).map(&:to_s).uniq.map do |operation|
            action_descriptor(candidate, operation)
          end
        end
      end

      def bounded_visible(value)
        return value unless value.is_a?(String) && value.length > VISIBLE_TEXT_CHARS

        "#{value[0, VISIBLE_TEXT_CHARS]}…"
      end

      def collect_evidence(node, items, seen)
        visible = { "role" => node["role"].to_s.downcase, "label" => node["name"].to_s,
                    "value" => scalar_value(node["value"]), "states" => Array(node["states"]).map(&:to_s) }
        add_evidence(items, seen, visible) unless visible["role"] == "window"
        Array(node["children"]).each do |child|
          collect_evidence(child, items, seen) if child.is_a?(Hash)
        end
      end

      def add_evidence(items, seen, visible)
        visible = visible.compact
        label = visible["label"].to_s
        value = visible["value"]
        return if label.empty? && (value.nil? || value.to_s.empty?)
        return if seen[visible]

        seen[visible] = true
        items << visible
      end

      def scalar_value(value)
        value if value.is_a?(String) || value.is_a?(Numeric) || value == true || value == false
      end
    end

    def initialize(scope:, snapshot:, window:, driver: "macos", read_only: false)
      @scope = scope
      @snapshot = snapshot
      @window = window
      @driver = driver
      @read_only = read_only
      validate!
      @state = build
    end

    def revision = @state.fetch("revision")
    def candidates = @state.fetch("candidates")

    private

    def validate!
      unless @snapshot.is_a?(Hash) && @snapshot["snapshot_id"].is_a?(String) && @snapshot["tree"].is_a?(Hash)
        raise DriverError, "Desktop observation requires a complete driver snapshot"
      end
      unless @window.is_a?(Hash) && @window["id"] == @scope.root &&
             @window["process_instance"] == @scope.process_instance
        raise ScopeLost, "The observed window is no longer the attached root surface"
      end

      observed_id = @snapshot.dig("window", "id")
      raise ScopeLost, "The AX snapshot belongs to another window" if observed_id && observed_id != @scope.root
    end

    def build
      observed_candidates = []
      walk(@snapshot["tree"], observed_candidates)
      candidates, ambiguous_actions = self.class.reject_ambiguous_actions(observed_candidates)
      candidates, possible_twins = withhold_possible_twins(candidates)
      ambiguous_actions += possible_twins
      candidates = withhold_actions_on_the_unseen(candidates) if selection_off_screen?(@snapshot["tree"])
      body = {
        "schema" => "wrangle.observation.v1", "driver" => @driver,
        "scope" => { "id" => @scope.id, "root" => @scope.root, "app" => @scope.app,
                     "pid" => @scope.pid, "process_instance" => @scope.process_instance },
        "window" => @window.slice("id", "bounds", "focused", "visible"),
        "snapshot_id" => @snapshot["snapshot_id"], "complete" => @snapshot.fetch("complete", true),
        "tree" => @snapshot["tree"], "candidates" => candidates,
        "ambiguous_actions" => ambiguous_actions,
        "coverage" => coverage(candidates, ambiguous_actions)
      }
      body["read_only"] = true if @read_only
      body["revision"] = fingerprint(body)
      body
    end

    def walk(node, candidates)
      candidate = candidate(node)
      candidates << candidate if candidate
      Array(node["children"]).each { |child| walk(child, candidates) if child.is_a?(Hash) }
    end

    def candidate(node)
      ref = node["ref_id"]
      return nil unless ref.is_a?(String)

      role = node["role"].to_s.downcase
      operations = operations(role, node)
      operations &= ["DRILL"] if Array(node["states"]).map(&:to_s).include?("disabled")
      operations -= ["PRESS"] if window_control?(role, node)
      return nil if operations.empty?

      {
        "ref" => ref, "role" => role, "subrole" => node["subrole"], "folder" => node["folder"] == true,
        "label" => node["name"].to_s,
        "value" => scalar(node["value"]), "states" => Array(node["states"]).map(&:to_s),
        "operations" => operations, "children_count" => node["children_count"],
        "target_key" => node["target_key"], "row_id" => node["row_id"],
        "row" => node["row_text"], "press_selects" => node["press_selects"]
      }.compact
    end

    # A named control that would not say what it can do may be the twin of one that did.
    def withhold_possible_twins(candidates)
      unread = unread_controls(@snapshot["tree"])
      return [candidates, []] if unread.empty?

      twins = []
      kept = candidates.filter_map do |candidate|
        same = unread.any? do |node|
          node["ref_id"] != candidate["ref"] && node["name"] == candidate["label"] &&
            node["role"].to_s.downcase == candidate["role"]
        end
        next candidate unless same

        (candidate["operations"] - ["DRILL"]).each do |operation|
          twins << self.class.action_descriptor(candidate, operation).merge("matches" => 2)
        end
        withhold(candidate, candidate["operations"] & ["DRILL"])
      end
      [kept, twins]
    end

    def unread_controls(node)
      own = node["operations_unread"] ? [node] : []
      own + Array(node["children"]).grep(Hash).flat_map { |child| unread_controls(child) }
    end

    # A selected row that is off screen would be acted on unseen, by a button or a key. Only an action
    # that merely selects something else is left.
    def withhold_actions_on_the_unseen(candidates)
      candidates.filter_map do |candidate|
        harmless = %w[DRILL SELECT]
        harmless << "PRESS" if candidate["press_selects"]
        withhold(candidate, candidate["operations"] & harmless)
      end
    end

    # `withheld` keeps what the control does offer, so that is not mistaken for a change afterwards.
    def withhold(candidate, kept)
      return candidate if kept == candidate["operations"]

      candidate.merge("operations" => kept, "withheld" => candidate["operations"] - kept) unless kept.empty?
    end

    def selection_off_screen?(node)
      node["selection_off_screen"] == true ||
        Array(node["children"]).grep(Hash).any? { |child| selection_off_screen?(child) }
    end

    def window_control?(_role, node)
      subrole = node["subrole"].to_s.delete_prefix("AX").downcase
      %w[closebutton minimizebutton zoombutton fullscreenbutton].include?(subrole) ||
        node["name"].to_s.match?(WINDOW_CONTROL)
    end

    def operations(role, node)
      observed = node["operations"]
      return native_operations(observed, node) if observed.is_a?(Array)

      offered = []
      offered << "DRILL" if node["children_count"].to_i.positive?
      offered.push("SET_TEXT", "CLEAR") if TEXT_ROLES.include?(role)
      offered << "TOGGLE" if TOGGLE_ROLES.include?(role)
      offered << "PRESS" unless role.empty? || role == "window"
      offered
    end

    def native_operations(observed, node)
      allowed = %w[PRESS SET_TEXT CLEAR TOGGLE EXPAND COLLAPSE OPEN SELECT KEY_RETURN KEY_ESCAPE]
      offered = observed.map(&:to_s) & allowed
      offered.unshift("DRILL") if node["children_count"].to_i.positive?
      offered.uniq
    end

    def scalar(value)
      value if value.is_a?(String) || value.is_a?(Numeric) || value == true || value == false
    end

    def coverage(candidates, ambiguous_actions)
      truncated = @snapshot["complete"] == false || truncated?(@snapshot["tree"])
      provenance = Array(@snapshot["provenance"])
      provenance = ["ax"] if provenance.empty?
      { "provenance" => provenance, "truncated" => truncated,
        "candidate_count" => candidates.length,
        "ambiguous_action_count" => ambiguous_actions.sum { |action| action.fetch("matches") },
        "ocr" => "not_used", "only_rows_off_screen" => only_rows_off_screen,
        "selection_off_screen" => (true if selection_off_screen?(@snapshot["tree"])) }.compact
    end

    # How many rows are off screen when nothing else is missing, else nil. The helper must say that
    # nothing was cut short, and every gap in the tree must be such rows.
    def only_rows_off_screen
      return nil unless @snapshot["complete"] == false && @snapshot["cut_short"] == false

      gaps = gaps(@snapshot["tree"])
      return nil if gaps.empty? || gaps.any? { |missing, off_screen| missing != off_screen }

      gaps.sum(&:first)
    end

    def gaps(node)
      own = node["children_count"].to_i.positive? ? [[node["children_count"], node["rows_off_screen"]]] : []
      own + Array(node["children"]).grep(Hash).flat_map { |child| gaps(child) }
    end

    def truncated?(node)
      node["children_count"].to_i.positive? || Array(node["children"]).any? do |child|
        child.is_a?(Hash) && truncated?(child)
      end
    end

    def fingerprint(body)
      # Non-actionable AX text can be intrinsically volatile (Finder's free-space status changes
      # when the proposal log is written). Revisions bind scope, coverage, and every offered target,
      # while the full tree remains available for inspection and progressive traversal.
      semantic = without_refs(body.except("snapshot_id", "tree"))
      Digest::SHA256.hexdigest(JSON.generate(Observation.canonical(semantic)))[0, 24]
    end

    def without_refs(value)
      case value
      when Hash
        value.each_with_object({}) do |(key, child), stripped|
          stripped[key] = without_refs(child) unless %w[ref ref_id].include?(key)
        end
      when Array then value.map { |child| without_refs(child) }
      else value
      end
    end
  end
end
