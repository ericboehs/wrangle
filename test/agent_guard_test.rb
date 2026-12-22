# frozen_string_literal: true

require "test_helper"

class AgentGuardTest < Minitest::Test
  def arguments(request, front = "Safari", **)
    Wrangle::AgentGuard.new(front:, spoken: "", pins: nil, browser: -> { flunk "no browser" }, **)
                       .arguments(request)
  end

  def blocked(request, front = "Safari", **options)
    error = assert_raises(Wrangle::AgentGuard::Refused, "#{front}: #{request}") do
      arguments(request, front, **options)
    end
    assert_match(/Blocked: .+Do not try to get around this.*by hand/m, error.message)
  end

  def test_every_click_form_and_late_refusals
    labels = %w[delete send buy pay purchase remove erase empty submit post restart confirm order checkout subscribe
                unsubscribe transfer install allow trust agree authorize discard trash reset]
    labels += ["Sign Out", "Log   Out", "Shut Down", "don't save", "Don’t Save", "OK", "Yes", "Continue",
               "Clear History…", "Logout", "Check out", "Checkout", "Archive", "Leave", "Replace"]
    labels.each do |label|
      ["click", "double click"].each do |verb|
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
    arguments("press cmd+d then press ctrl+q then press shift+d then press space then press return", "Notes")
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
    blocked("open Slack then open example.com then press enter")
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

  # A typed javascript:, file: or shortcuts: address runs in the page or on the Mac: only `open URL` navigates.
  def test_return_never_ends_an_address
    ["press return", 'type "yes" then press enter', 'type "yes\n"', "press cmd+l then press tab then press return",
     'press cmd+l then type "javascript:document.forms[0].submit()" then press return',
     'press cmd+l then type "github.com" then press return', 'open example.com then press cmd+l then type "a b\n"',
     'press cmd+l then type "shortcuts://run-shortcut?name=x\n"', "open example.com then press return"]
      .each { blocked(_1) }
  end

  # Return and newlines go only to a few plain editors; every other app, known or not, may send with them.
  def test_return_only_in_listed_editors
    [%w[TextEdit com.apple.TextEdit], %w[Notizen com.apple.Notes], "Notes", "TextEdit"].each do |front|
      arguments('press return then type "a\nb"', front)
    end
    [%w[Zen app.zen-browser.zen], ["Google Chrome Canary", "com.google.Chrome.canary"],
     %w[Gmail com.google.Chrome.app.kmhopmchchfpfdcdjodmpfaaphdclmlj], %w[zoom.us us.zoom.xos],
     %w[Messenger com.facebook.archon], %w[Element im.riot.app], %w[Notes com.example.fake-notes], "Unknown App"]
      .each do |front|
      blocked("press return", front)
      blocked('type "hi\n"', front)
    end
    blocked("open TextEdit then open Zoom then press return", "Notes")
  end

  # Names change with the language; the bundle identifier does not.
  def test_apps_match_by_bundle_identifier_too
    [%w[Systemeinstellungen com.apple.systempreferences], ["Terminal Pro", "com.apple.Terminal"],
     ["Hyper", ""], ["Tabby", ""], ["Sublime Text", ""], %w[Sublime com.sublimetext.4], ["Raycast", ""],
     %w[X com.raycast.macos], %w[Alfred com.runningwithcrayons.Alfred], %w[IDE com.jetbrains.intellij],
     %w[Code-Insiders com.microsoft.VSCodeInsiders]].each { blocked("press tab", _1) }
    [%w[Bitwarden com.bitwarden.desktop], %w[Passwörter com.apple.Passwords], %w[X org.keepassxc.keepassxc],
     ["Authy Desktop", ""], ["KeePassXC", ""]].each do |front|
      blocked(nil, front)
    end
    %w[Bitwarden KeePassXC Raycast Hyper].each { blocked("open #{_1}", "Notes") }
    assert_equal %w[this-mac --app Notizen --require-front], arguments(nil, %w[Notizen com.apple.Notes])
  end

  def test_launchers_force_quit_menus_and_context_menus
    ["press alt+space", "press option space", "press cmd+option+escape", "press ctrl+f2", "press ctrl+F8",
     "right click Reply", "press cmd+space"].each { blocked(_1, "Notes") }
    arguments("press f2 then press escape then press space", "Notes")
  end

  # Only the hosts the user said, with nothing in the address that could carry screen contents away.
  def test_addresses_need_a_spoken_host_and_no_query
    spoken = "open github and then check bbc news, localhost:3000"
    %w[github.com github.com/ericboehs/wrangle www.github.com bbc.co.uk localhost:3000].each do |url|
      arguments("open #{url}", "Notes", spoken:)
    end
    ["evil.tld/x", "github.com/?d=123456", "github.com/a#123456", "githubb.com", "github.com.evil.tld",
     "localhost:4000", "127.0.0.1", "hub.com"].each do |url|
      blocked("open #{url}", "Notes", spoken:)
    end
    blocked("open github.com", "Notes")
  end

  def test_a_run_stays_in_the_apps_it_was_given
    Dir.mktmpdir do |dir|
      pins = File.join(dir, "pins")
      Wrangle::AgentGuard.pin(pins, "Notes", "com.apple.Notes")
      browser = -> { %w[Safari com.apple.Safari] }
      assert arguments(nil, %w[Notizen com.apple.Notes], pins:)
      blocked(nil, %w[Notes com.example.other], pins:)
      blocked("press tab", %w[Slack com.tinyspeck.slackmacgap], pins:)
      blocked(nil, %w[Safari com.apple.Safari], pins:)
      arguments("open TextEdit then open github.com", %w[Notes com.apple.Notes], pins:, browser:, spoken: "github")
      assert arguments("press tab", %w[Safari com.apple.Safari], pins:)
      assert arguments("press tab", "TextEdit", pins:)
      blocked(nil, "Slack", pins:)
      blocked(nil, "Notes", pins: File.join(dir, "missing"))
    end
  end

  def test_spotlight_editors_and_the_text_under_a_click
    blocked("press cmd+space")
    ["Code", "Cursor", "Zed", "Xcode", "Visual Studio Code", "Activity Monitor", "SecurityAgent"].each do |app|
      blocked("type hello", app)
    end
    ["merge", "force quit", "publish", "approve", "uninstall"].each { blocked("click #{_1}") }
    pattern = Regexp.new(Wrangle::AgentGuard::RISK, Regexp::IGNORECASE)
    assert_match pattern, "Delete Account"
    assert_match pattern, "Don't Save"
    refute_match pattern, "Account settings"
  end

  def test_only_the_checked_batch_is_sent
    request = 'open Calculator then type "1 and 2" then scroll down'
    args = arguments(request, "Google Chrome")
    assert_equal ["this-mac", "--app", "Google Chrome", "--require-front", "--refuse-text"], args.take(5)
    assert_equal "--batch", args[-2]
    assert_equal Wrangle::Instant.new(here: true).steps(request), JSON.parse(args.last)
  end
end
