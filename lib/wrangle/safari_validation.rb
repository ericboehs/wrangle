# frozen_string_literal: true

module Wrangle
  # The checks an action passes before anything is sent to the page. Each refusal is an
  # ArgumentError raised before dispatch: a decision that names something the page never offered, or
  # offered in a shape Wrangle will not carry out, never reaches Safari.
  module SafariValidation
    private

    def validate!(url, window_id, display, bounds)
      if @attaching && !identifier?(window_id)
        raise ArgumentError, "window_id must be the id of an existing Safari window"
      end
      if !@attaching && !(url.is_a?(String) && !url.strip.empty?)
        raise ArgumentError, "Supply a URL for a dedicated Safari window"
      end
      raise ArgumentError, "Choose either a display or explicit bounds" if display && bounds
      if display && !(display.is_a?(Integer) && !display.negative?)
        raise ArgumentError, "display must be a non-negative index"
      end
      return unless bounds && !(bounds.size == 4 && bounds.all?(Integer))

      raise ArgumentError, "bounds must be four integers: x, y, width, height"
    end

    def validate_tab!(window_id, display, bounds)
      raise ArgumentError, "A tab opens in an existing window, not beside one it attaches to" if @attaching
      raise ArgumentError, "in_window must be the id of a Safari window" unless identifier?(window_id)
      raise ArgumentError, "A tab takes its window's place; drop display and bounds" if display || bounds
    end

    def validate_action!(observed, kind, text, select_range, files = nil)
      raise ArgumentError, "Unsupported Safari action" unless Safari::ACTION_KINDS.include?(kind)

      if kind == "upload"
        raise ArgumentError, "Text is valid only for a Safari fill action" if text
        raise ArgumentError, "--select-range requires START:END on a fill ref without --text" if select_range

        validate_target!(observed, kind)
        return Upload.prepare(observed, files)
      end
      raise ArgumentError, "--file is valid only for a Safari upload action" if files && !files.empty?

      if select_range.nil?
        validate_text!(kind, text)
      elsif kind != "fill" || !text.nil? || !select_range.is_a?(String) ||
            !select_range.match?(/\A\d{1,10}:\d{1,10}\z/) || select_range.to_i >= select_range.split(":").last.to_i
        raise ArgumentError, "--select-range requires START:END (start < end) on a fill ref without --text"
      end
      validate_target!(observed, kind)
      validate_extra!(observed, kind)
      nil
    end

    def validate_text!(kind, text)
      if kind == "fill"
        unless text.is_a?(String) && !text.empty? && text.length <= Safari::MAX_TEXT
          raise ArgumentError, "Safari text input requires a non-empty string of at most #{Safari::MAX_TEXT} characters"
        end
      elsif !text.nil?
        raise ArgumentError, "Text is valid only for a Safari fill action"
      end
    end

    def validate_target!(observed, kind)
      raise ArgumentError, "Safari select requires an observed option value" if kind == "select" &&
                                                                                !observed["value"].is_a?(String)
      if kind == "scroll" && !(observed["delta"].is_a?(Integer) && !observed["delta"].zero?)
        raise ArgumentError, "Safari scroll requires a non-zero integer delta"
      end
      return unless Safari::NEEDS_NODE.include?(kind) && !observed["node"].is_a?(Integer)

      raise ArgumentError, "Safari actions require an observed node"
    end

    def validate_extra!(observed, kind)
      if kind == "key" && !Safari::KEYS.include?(observed["key"])
        raise ArgumentError, "Safari key requires an offered key"
      end
      return unless kind == "dialog" && !(observed["message"].is_a?(String) && !observed["message"].empty?)

      raise ArgumentError, "Allowing a confirm requires the message the page asked"
    end
  end
end
