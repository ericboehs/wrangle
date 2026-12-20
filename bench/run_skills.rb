# frozen_string_literal: true

require "tmpdir"
require "shellwords"

module Bench
  module_function

  def with_run_skills(keep:)
    return yield if keep

    previous = ENV.fetch("WRANGLE_SKILLS_DIR", nil)
    path = fresh_skills_dir
    ENV["WRANGLE_SKILLS_DIR"] = path
    yield
  ensure
    if path
      ENV["WRANGLE_SKILLS_DIR"] = previous
      vm ? guest("rm -rf #{path.shellescape}") : FileUtils.remove_entry_secure(path)
    end
  end

  def fresh_skills_dir
    return Dir.mktmpdir("wrangle-skills-") unless vm

    path, status = guest("mktemp -d /tmp/wrangle-skills-XXXXXXXX")
    raise "Cannot isolate guest skills" unless status.zero? && path.strip.match?(%r{\A/tmp/wrangle-skills-\w+\z})

    path.strip
  end
end
