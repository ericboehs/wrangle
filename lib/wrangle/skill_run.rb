# frozen_string_literal: true

require_relative "skill_chooser"
require_relative "skill_teacher"

module Wrangle
  # Turns a request into the plan the existing loop already knows how to run.
  #
  # An explicit plan wins, because the caller already supplied the procedure. A miss leaves the
  # original goal alone. Teaching happens only after the loop reports success, and a save failure
  # is recorded rather than thrown away with the work that just succeeded.
  class SkillRun
    Prepared = Data.define(:request, :plan, :resolution, :host, :app, :supplied_plan)

    def self.store_for(request)
      dir = request["skills_dir"]
      dir ? SkillStore.new(dir:) : SkillStore.default
    end

    def self.skip?(request, store)
      request["no_skill"] || present(request["plan"]).any? || store.none?
    end

    def self.prepare(request, store:, app:, host:, asker:)
      supplied = present(request["plan"])
      return skipped(request, app, supplied, skip_source(request, supplied)) if skip?(request, store)

      resolution = SkillChooser.new(store:, asker:).choose(app:, host:, goal: request.fetch("goal"))
      apply(request, resolution, app, host, supplied)
    end

    def self.complete(summary, prepared, store:, page:, teach:, goal: nil, plan: nil)
      body = summary.merge("skill" => prepared.resolution.to_h)
      return body unless teach && succeeded?(summary)

      body.merge("taught" => teach_now(prepared, goal || summary["goal"], store, page, plan:,
                                                                                       actions: summary["actions"]))
    end

    INVERSE = { "TOGGLE" => "TOGGLE", "EXPAND" => "COLLAPSE", "COLLAPSE" => "EXPAND" }.freeze

    IDENTITY = %w[leg role label target_key subrole].freeze

    def self.teachable?(action, following)
      return false unless action["dispatch"] == "delivered"
      return true if action["effect"] == "verified"

      operation = action["operation"]
      return false if retried?(action, following)
      return true if operation.to_s.start_with?("KEY_")

      before, after = action.values_at("before_revision", "after_revision")
      %w[PRESS OPEN].include?(operation) && %w[unchanged unverified].include?(action["effect"]) &&
        before && after && before != after
    end

    # A retry is the same delivered operation on the same target with nothing observed to change in
    # between. Next on page a (a->b) followed by Next on page b (b->c) is two real steps.
    def self.retried?(action, following)
      return false unless following && following["dispatch"] == "delivered" &&
                          following["operation"] == action["operation"] &&
                          following.values_at(*IDENTITY) == action.values_at(*IDENTITY)

      before, after = action.values_at("before_revision", "after_revision")
      after.nil? || before == after || following["before_revision"] == before
    end

    def self.teachable_actions(actions)
      list = Array(actions)
      list.each_with_index.with_object([]) do |(action, index), kept|
        next unless teachable?(action, list[index + 1])

        previous = kept.last
        if previous && INVERSE[previous["operation"]] == action["operation"] &&
           previous.values_at(*IDENTITY) == action.values_at(*IDENTITY)
          kept.pop
        else
          kept << action
        end
      end
    end

    # The teachable actions of a successful run, as replayable steps. Text is recorded only by where
    # it came from; an action whose text had no offered source makes the run plan-only.
    def self.steps_from(actions, legs)
      steps = teachable_actions(actions).map do |action|
        source = action.dig("text", "source")
        return nil if action["operation"] == "SET_TEXT" && !source.to_s.match?(UiSkill::STEP_TEXT_SOURCE)

        { "leg" => [action["leg"].to_i, legs.length - 1].min, "operation" => action["operation"],
          "role" => action["role"].to_s, "label" => action["label"].to_s, "text_source" => source }.compact
      end
      steps.empty? || steps.length > UiSkill::MAX_STEPS ? nil : steps
    end

    def self.succeeded?(summary)
      return summary["status"] == "done" if summary.key?("status")

      summary["stopped"] == "DONE" && summary["proven"] != false
    end

    def self.present(values)
      Array(values).filter_map { |value| value.to_s.empty? ? nil : value.to_s }
    end

    def self.skip_source(request, supplied)
      return "disabled" if request["no_skill"]
      return "explicit_plan" if supplied.any?

      "none"
    end

    def self.skipped(request, app, supplied, source)
      plan = supplied.empty? ? [request.fetch("goal")] : supplied
      Prepared.new(
        request:, plan:, resolution: SkillChooser::Resolution.skipped(source),
        host: nil, app:, supplied_plan: supplied
      )
    end

    def self.apply(request, resolution, app, host, supplied)
      goal = request.fetch("goal")
      plan = resolution.applied? ? resolution.skill.plan_for(goal) : [goal]
      working = resolution.applied? ? request.merge("plan" => plan) : request
      Prepared.new(request: working, plan:, resolution:, host:, app:, supplied_plan: supplied)
    end

    def self.teach_now(prepared, goal, store, page, plan: nil, actions: nil)
      skill = prepared.resolution.skill
      skill = nil unless skill&.goal_digest == UiSkill.goal_digest(goal)
      planned = plan&.any? && prepared.supplied_plan.empty? && !skill
      legs = planned ? plan : legs_for(prepared, goal)
      SkillTeacher.new(store).teach(
        app: prepared.app, host: prepared.host || UiSkill.host_of(page && page["url"]), goal:,
        legs:, stop: skill&.stop,
        existing_id: skill&.id, steps: steps_from(actions, legs)
      )
    rescue SkillInvalid, SystemCallError => e
      { "saved" => false, "error" => e.message }
    end

    def self.legs_for(prepared, goal)
      return prepared.supplied_plan if prepared.supplied_plan.any?
      return prepared.resolution.skill.legs if prepared.resolution.skill

      [goal.to_s]
    end
  end
end
