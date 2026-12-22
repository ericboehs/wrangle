# frozen_string_literal: true

require "test_helper"

class AgentGuardTest < Minitest::Test
  def arguments(request, front = "Safari")
    Wrangle::AgentGuard.new(front:).arguments(request)
  end

  def blocked(request, front = "Safari")
    error = assert_raises(Wrangle::AgentGuard::Refused, "#{front}: #{request}") { arguments(request, front) }
    assert_match(/Blocked: .+Do not try to get around this.*by hand/m, error.message)
  end

  def test_every_click_form_and_late_refusals
    labels = %w[delete send buy pay purchase remove erase empty submit post restart confirm order checkout subscribe
                unsubscribe transfer install allow trust agree authorize discard trash reset]
    labels += ["Sign Out", "Log   Out", "Shut Down", "don't save", "Don’t Save"]
    labels.each do |label|
      ["click", "double click", "right click"].each do |verb|
        blocked(%(open Notes then type hi then #{verb} "Please #{label.upcase}…"))
      end
    end
    blocked("open Notes then something unknown")
    arguments('click "Sender postage payment agreeable trustworthy" then type "delete"')
  end

  def test_shortcuts_use_normalized_modifiers_in_any_order
    ["cmd+q", "shift command q", "command delete", "super+Backspace", "cmd+return", "win enter",
     "shift+cmd+d", "command shift D", "control option space", "alt+ctrl+space"].each do |combo|
      blocked("click Help then press #{combo}")
    end
    arguments("press cmd+d then press ctrl+q then press shift+d then press space then press return")
  end

  def test_target_follows_every_open
    ["Messages", "Mail", "Slack", "Microsoft Teams", "Microsoft Outlook", "Discord", "WhatsApp", "Telegram",
     "Signal"].each do |app|
      blocked("press enter", app)
      blocked("open Notes then open #{app.downcase} then hit shift return")
      blocked("open #{app} then type \"yes\nno\"")
      blocked('type "yes\\n"', app)
      blocked("type \"yes\r\"", app)
    end
    arguments("open Notes then press Return", "Mail")
    arguments("open Slack then open example.com then press enter")
  end

  def test_blocked_apps_and_looks
    ["Terminal", "iTerm", "iTerm2", "Ghostty", "kitty", "Alacritty", "WezTerm", "Warp", "Rex", "1Password",
     "Passwords", "Keychain Access", "System Settings", "Script Editor", "Automator", "Shortcuts"].each do |app|
      blocked("type hello", app)
      blocked("click Edit", app.upcase)
      blocked("press space", app)
      blocked("scroll up", app)
      blocked("open Notes then open #{app} then open Safari")
    end
    [nil, " ", "1Password", "Passwords", "Keychain Access"].each do |app|
      blocked(nil, app)
      blocked("open Notes", app)
    end
    assert_equal %w[this-mac --app Terminal --require-front], arguments(nil, "Terminal")
  end

  def test_only_the_checked_batch_is_sent
    request = 'open Calculator then type "1 and 2" then scroll down'
    args = arguments(request, "Google Chrome")
    assert_equal ["this-mac", "--app", "Google Chrome", "--require-front", "--batch"], args.take(5)
    assert_equal Wrangle::Instant.new(here: true).steps(request), JSON.parse(args.last)
  end
end
