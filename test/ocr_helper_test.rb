# frozen_string_literal: true

require "open3"
require_relative "test_helper"

# The Linux text reader's own logic, run in python with the reader faked.
class OcrHelperTest < Minitest::Test
  def test_the_helpers_own_checks
    out, status = Open3.capture2e("python3", File.expand_path("ocr_helper_check.py", __dir__))

    assert_predicate status, :success?, out
  end
end
