# frozen_string_literal: true

require "test_helper"

# A match on a page's text is often the wrong line to read alone: the date matches, the title is two
# lines up. Context brings the record with it, and has to do so the way grep -C does.
class TextFilterTest < Minitest::Test
  LINES = %w[alpha beta gamma delta epsilon zeta eta theta].freeze

  def grep(pattern, context: 0) = Wrangle::TextFilter.grep(LINES, pattern, context:)

  def test_without_context_only_matching_lines_are_returned
    assert_equal %w[gamma eta], grep("^(gamma|eta)$")
  end

  def test_matching_ignores_case
    assert_equal %w[delta], grep("DELTA")
  end

  def test_context_brings_lines_on_either_side
    assert_equal %w[beta gamma delta], grep("gamma", context: 1)
  end

  def test_context_is_clipped_at_the_ends
    assert_equal %w[alpha beta gamma], grep("alpha", context: 2)
    assert_equal %w[eta theta], grep("theta", context: 1)
  end

  def test_separate_groups_are_split_like_grep
    assert_equal %w[alpha beta -- zeta eta theta], grep("^(alpha|eta)$", context: 1)
  end

  # grep merges windows that overlap or touch, rather than printing a separator between them.
  def test_overlapping_and_adjacent_windows_merge
    assert_equal %w[alpha beta gamma delta epsilon], grep("^(beta|delta)$", context: 1)
    assert_equal %w[beta gamma delta epsilon zeta], grep("^(gamma|epsilon)$", context: 1)
  end

  def test_no_match_is_nothing
    assert_empty grep("omega", context: 3)
  end

  def test_negative_context_is_refused
    assert_raises(ArgumentError) { grep("alpha", context: -1) }
  end
end
