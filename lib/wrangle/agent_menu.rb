# frozen_string_literal: true

module Wrangle
  # The app reads the menu through the same private-file checks as a request. Recheck a pick against
  # the session snapshot: an edit between the menu opening and a new process must not revive a removed id.
  module AgentMenu
    private

    def list_models
      choices = @models.choices.map { |model, name| { model:, name: } }
      emit("choices", choices:, rules: @models.restricted?)
      0
    end

    def unavailable
      emit("unavailable", text: @pick)
      failed("That model is unavailable. Back to Automatic for the next request.")
    end

    # Only launch arguments, never a line from a tool or the model, can select a model.
    def session_model(argv)
      rest = argv.drop(1)
      menu = rest.first == "--menu"
      rest = rest.drop(1) if menu
      @show_model = (menu || rest.first == "--pick") && @models.choices.size > 1
      return true if rest.empty?
      return unless rest.size == 2 && !rest.last.empty?

      case rest.first
      when "--model" then rest.last
      when "--pick" then @pick = rest.last
      end
    end

    def announce_model
      return unless @selected && !@draft && @announced != [@turn, @selected]

      @announced = [@turn, @selected]
      emit("model", text: @models.choices.fetch(@selected) { @selected.split("/").last })
    end
  end
end
