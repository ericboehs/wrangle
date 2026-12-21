# frozen_string_literal: true

module Bench
  module_function

  def learn(task, site, options, server_log)
    id = task.fetch("id")
    file = "/Users/admin/Documents/wrangle-notes-#{id}.txt".shellescape
    notes = ""
    attempts = []
    1.upto(options[:learn]) do |number|
      if number > 1
        clear_site_log(server_log)
        break if prepare(task) == false
      end
      @scores.delete(id)
      current = task.merge("attempt" => number, "total" => options[:learn])
      row = run_attempt(current, site, options, server_log) do
        current["notes_unavailable"] = !open_learning_notes(file, notes)
      end
      notes = merge_learning_notes(notes, read_learning_notes(file, notes), number) unless current["notes_unavailable"]
      path = File.join(notes_directory, "#{id}-attempt#{number}.txt")
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, notes)
      attempts << row.merge("attempt" => number, "notes" => path)
    end
    best_attempt(id, attempts)
  end

  def best_attempt(id, attempts)
    best = attempts.max_by { |row| [row["passed"] ? 1 : 0, row.fetch("score", -1)] }
    outcomes = attempts.map { |row| row.fetch("score") { row["passed"] ? "PASS" : "FAIL" } }
    outcome = best.key?("score") ? "Rule #{best["score"]}" : outcomes[best["attempt"] - 1]
    puts "#{id}: best #{outcome} on attempt #{best["attempt"]}; #{outcomes.join(" → ")}"
    best.merge("attempts" => attempts)
  end

  NOTES_WINDOW = <<~APPLESCRIPT
    tell application "TextEdit"
      repeat 40 times
        if exists front window then exit repeat
        delay 0.1
      end repeat
      set bounds of front window to {1067, 30, 1600, 1000}
    end tell
  APPLESCRIPT

  def notes_directory = File.join(ROOT, "bench/results/notes")

  def open_learning_notes(file, notes, shell: Open3)
    _, status = shell.capture2e("tart", "exec", "-i", vm, "sh", "-c", "cat > #{file}", stdin_data: notes)
    raise "write failed" unless status.success?
    unless osa('if application "TextEdit" is running then tell application "TextEdit" to quit saving no').last.zero?
      raise "quit failed"
    end
    raise "open failed" unless guest("open -a TextEdit #{file}").last.zero?
    raise "window unavailable" unless osa(NOTES_WINDOW).last.zero?

    true
  rescue StandardError => e
    warn "Continuing without TextEdit notes: #{e.message}"
    false
  end

  # The history only grows: the agent writes just this attempt's notes, and they are added under a
  # heading, so the 2000-character limit on one SET_TEXT never forces it to condense earlier ones.
  def merge_learning_notes(history, written, number)
    written = written.to_s.strip
    return history if written.empty? || written == history.strip
    return written if !history.empty? && written.start_with?(history.strip)

    [history.strip, "## Attempt #{number}\n#{written}"].reject(&:empty?).join("\n\n")
  end

  def read_learning_notes(file, previous)
    text, code = osa('tell application "TextEdit" to get text of document 1')
    return text.delete_suffix("\n") if code&.zero?

    text, code = guest("cat #{file}")
    return text if code&.zero?

    warn "Cannot read TextEdit notes; keeping previous notes"
    previous
  end

  def learning_prompt(task)
    attempt = task.fetch("attempt")
    intro = "This is attempt #{attempt} of #{task.fetch("total")}."
    return "#{intro} TextEdit notes are unavailable; continue without notes." if task["notes_unavailable"]

    source = attempt == 1 ? "Your notes are empty so far and" : "Notes from your earlier attempts"
    <<~PROMPT
      #{intro} #{source} are open in TextEdit (desktop tool, app "TextEdit"): read them before you start. Anything you learned in an earlier attempt counts as shown to you. Before you stop, and right after a game over, update the notes with everything that would help your next attempt (what each rule needed, what worked, what to avoid): attach to TextEdit with the desktop tool and set the document's text to only your new notes from this attempt (the earlier notes are kept and yours are added to them, so do not copy them). Line breaks are fine.
      Only for SET_TEXT on this TextEdit notes document, use act with approve: true. Keep this attempt's notes within 2000 characters.
    PROMPT
  end
end
