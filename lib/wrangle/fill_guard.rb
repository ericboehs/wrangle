# frozen_string_literal: true

module Wrangle
  # A fill replaces the target's text, so the text it had cannot make the decision stale: a field a
  # page keeps rewriting (a live counter, an editor that reformats, a game that edits the password)
  # used to refuse every fill aimed at it. What still counts is everything else: the same element
  # (its identity), its role, read-only and disabled state, the document, route and viewport, and
  # every other field. Dropped are its name and value, its own entry in the form state, and the text
  # around it, which on such a page changes with it.
  module FillGuard
    module_function

    # One [page key, element guard] pair, with the target's own text taken out.
    def overwritten(pair)
      key, guard = pair
      return pair unless key.is_a?(Hash) && guard.is_a?(Hash) && guard["self"].is_a?(Array)

      own = guard["self"].first
      mine = guard["self"].dup
      mine[2] = mine[3] = nil
      form = Array(key["form"]).reject { |field| field.is_a?(Array) && field.first == own }
      [key.merge("form" => form), guard.merge("self" => mine, "scope" => nil)]
    end
  end
end
