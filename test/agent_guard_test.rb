# frozen_string_literal: true

require "test_helper"

class AgentGuardTest < Minitest::Test
  # What the user said is the request itself unless a test says otherwise.
  def arguments(request, front = "Safari", spoken: request.to_s, **)
    Wrangle::AgentGuard.new(front:, spoken:, run: nil, browser: -> { flunk "no browser" }, **)
                       .arguments(request)
  end

  def blocked(request, front = "Safari", **options)
    error = assert_raises(Wrangle::AgentGuard::Refused, "#{front}: #{request}") do
      arguments(request, front, **options)
    end
    assert_match(/Blocked: .+Do not try to get around this.*by hand/m, error.message)
  end

  # Nothing is done either, but the agent may say it another way.
  def unknown(request, ...)
    error = assert_raises(Wrangle::AgentGuard::Refused, request.to_s) { arguments(request, ...) }
    assert_match(/\ANothing was done: .*Say it as one of/, error.message)
  end

  def test_dotted_site_names_are_only_whole_addresses
    assert_equal ["x.com"], Wrangle::AgentGuard::SITES["x.com"]
    refute Wrangle::AgentGuard::SITES.key?("x")
    %w[x xacom x.com.example sub.x.com].each do |word|
      guard = Wrangle::AgentGuard.new(front: "Viewer", spoken: "open #{word}", run: nil, asks: true)
      assert_match(/did not name/, guard.checked("open https://x.com").first.asks.join)
    end
  end

  def test_playback_stays_strict_and_needs_no_browser_in_front
    args = arguments("play the video then pause the video", %w[Safari com.apple.Safari])
    assert_includes args, "--require-front"
    assert_includes args, "--refuse-text"
    assert_equal %w[play pause].map { { "action" => _1, "app" => "YouTube" } }, JSON.parse(args.last)
    # The video may be in a window behind another app.
    assert_equal [{ "action" => "pause" }], JSON.parse(arguments("pause it", %w[Notes com.apple.Notes]).last)
  end

  def test_a_click_on_one_of_several_is_judged_by_its_own_words
    batch = JSON.parse(arguments('click the second "Add to cart"').last)
    assert_equal({ "action" => "click", "says" => "Add to cart", "number" => 2, "wait" => 0.2 }, batch.first)
    blocked('click the second "Delete"')
    guard = Wrangle::AgentGuard.new(front: "Safari", spoken: "delete it", run: nil, asks: true)
    { "second" => "number 2 of several, from the top", "last" => "the last of several" }.each do |which, words|
      _, detail = Wrangle::AgentGuard.question(guard.checked(%(click the #{which} "Delete")).first)
      assert_equal "Click “Delete” (#{words})", detail.lines.first.chomp
    end
    # Wording the agent may put another way, not a limit.
    error = assert_raises(Wrangle::AgentGuard::Refused) { arguments("click the top result") }
    assert_match(/\ANothing was done: .*in quotes/, error.message)
    claude = Wrangle::AgentGuard.new(front: "Claude", spoken: "click Notes", run: nil, asks: true)
    assert_empty claude.checked('click "Notes"').first.asks
    assert_match(/several places/, claude.checked('click the second "Notes"').first.asks.first)
  end

  def test_an_address_in_a_named_browser_is_checked_like_any_other
    said = Wrangle::AgentGuard.new(front: "Notes", spoken: "Open GitHub billing in Safari", run: nil, asks: true)
    checked = ->(request) { said.checked(request).first }
    step = checked["open https://github.com in Safari"]
    assert_equal({ "action" => "open", "url" => "https://github.com", "app" => "Safari" }, step.step)
    assert_empty step.asks
    billing = checked["open https://github.com/settings/billing in Safari"]
    assert_match(/did not say the path/, billing.asks.join)
    question, detail = Wrangle::AgentGuard.question(billing)
    assert_equal "Let the agent do this in Safari?", question
    assert_match(%r{\AOpen https://github.com/settings/billing in Safari$}, detail)
    assert_match(/did not name evil.example/, checked["open evil.example in Safari"].asks.join)
    assert_match(/carry what is on screen/, checked["open github.com/?q=x in Safari"].asks.join)
    assert_raises(Wrangle::AgentGuard::Refused) { checked["open https://me@github.com in Safari"] }
  end

  # The default browser may only hand addresses on (URL Router): the run goes on in the browser that came up.
  def test_only_a_browser_that_came_to_the_front_is_added_to_the_run
    pinned = []
    run = Struct.new(:said, :asks) { define_method(:pin) { |*app| pinned << app } }.new("", true)
    router = -> { ["URL Router", "com.example.router"] }
    [["Safari", "com.apple.Safari"], ["Mail", "com.apple.mail"], ["Safari", ""]].each do |front|
      Wrangle::AgentGuard.new(front:, run:, browser: router).pin_browser
    end
    # A default that is a browser is where it opened, whatever is in front by now.
    Wrangle::AgentGuard.new(front: ["Google Chrome", "com.google.Chrome"], run:,
                            browser: -> { ["Safari", "com.apple.Safari"] }).pin_browser
    assert_equal [["Safari", "com.apple.Safari"]], pinned
  end

  def test_what_is_never_opened_stays_blocked
    ["file:///etc/passwd", '"file:///etc/passwd"', "javascript:alert(1)", "https://me@evil.example", "~/.ssh/config",
     "/Applications/Utilities/Terminal.app"].each { blocked("open #{_1}") }
    blocked("go to the second tab", "Mail")
  end

  def test_wording_nobody_understands_is_no_limit
    error = assert_raises(Wrangle::AgentGuard::Refused) { arguments("open the billing page of GitHub") }
    assert_match(/\ANothing was done: .*Say it as one of/, error.message)
    refute_match(/Blocked|by hand/, error.message)
  end

  def test_every_click_form_and_late_refusals
    labels = %w[delete send buy pay purchase remove erase empty submit post restart order checkout subscribe
                unsubscribe transfer install allow trust authorize discard trash reset publish merge deploy]
    labels += ["Move to bin", "Empty bin", "Force push", "Force-push", "Revoke", "Terminate", "Donate", "Block user",
               "Block sender", "Block contact", "Block caller", "Block this number", "Block and report", "Book now",
               "Reserve now", "Place bid", "Start trial", "Start free trial", "Roll back", "Clear History",
               "Clear data", "Wipe", "Make public", "Make private", "Transfer ownership"]
    ["Blocked users", "Block", "Block quote", "Book", "Terms", "Trial balance", "Bin locations"].each do |label|
      arguments(%(click "#{label}"))
    end
    labels += ["Shut Down", "don't save", "Don’t Save", "Check out", "Checkout", "Repost", "Retweet", "Reply",
               "Force Quit", "Uninstall", "Cancel Subscription", "Cancel your free trial", "Close account",
               "Cancel Disney+ subscription", "Cancel 30-day trial", "Cancel my Apple Music family subscription",
               "Cancel plan", "Cancel\u00a0subscription"]
    labels.each do |label|
      ["click", "double click"].each do |verb|
        blocked(%(open Notes then type hi then #{verb} "Please #{label.upcase}…"))
      end
    end
    unknown("open Notes then something unknown")
    ["Clear History", "Archive message", "Quit", "Disable", "Log Out", "Sign Out", "Logout", "Sign-out"].each do |label|
      blocked(%(click "#{label}"))
      assert_match(/archive, clear, quit or sign out/, asks(%(click "#{label}")).join)
    end
    refute_match(/archive|disable/, Wrangle::AgentGuard::STRICT.last)
    %w[Cancel Close Account Subscriptions].each { arguments(%(click "#{_1}")) }
    # Cut words, and generic buttons the Mac tool judges by their dialog, no longer ask by themselves.
    %w[Replace Comment Share Follow Like Leave Run Execute
       Commit Push Auto-fill Autofill OK Yes
       Continue Confirm Accept Agree Approve].each { arguments(%(click "#{_1}")) }
    arguments('click "Sender postage payment agreeable trustworthy likely runway" then type "delete"')
  end

  def test_shortcuts_use_normalized_modifiers_in_any_order
    ["cmd+q", "shift command q", "command delete", "super+Backspace", "cmd+return", "win enter",
     "shift+cmd+d", "command shift D", "control option space", "alt+ctrl+space"].each do |combo|
      blocked("click Help then press #{combo}")
    end
    arguments("press cmd+s then press ctrl+q then press space then press return", "Notes")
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

  # The Mac tool matches app names without spaces and hyphens, so the lists must too.
  def test_blocked_apps_however_they_are_spaced
    ["web storm", "X-code", "key chain access", "Key-Chain Access", "1 password", "system-settings",
     "x code", "visual studio-code", "pass words", "mac vim"].each { blocked("open #{_1}", "Notes") }
    arguments("open text edit", "Notes")
    # Nothing is allowed by a loose match: Return is free only in the app's own name.
    blocked('open text edit then type "hi\n"', "Notes")
  end

  def test_blocked_apps_and_looks
    %w[Terminal iTerm iTerm2 Ghostty kitty Alacritty WezTerm Warp Rex Hyper Tabby].each do |app|
      arguments("open #{app} then click Edit then scroll up then type hello", "Notes")
      blocked("press return", app)
    end
    ["Code", "MacVim", "Xcode", "1Password",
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
    assert_equal looking("Terminal"), arguments(nil, "Terminal")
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
    [%w[Systemeinstellungen com.apple.systempreferences], ["IDE Pro", "com.apple.dt.Xcode"],
     ["Nova", ""], ["Cursor", ""], ["Sublime Text", ""], %w[Sublime com.sublimetext.4], ["Raycast", ""],
     %w[X com.raycast.macos], %w[Alfred com.runningwithcrayons.Alfred], %w[IDE com.jetbrains.intellij],
     %w[Code-Insiders com.microsoft.VSCodeInsiders]].each { blocked("press tab", _1) }
    [%w[Bitwarden com.bitwarden.desktop], %w[Passwörter com.apple.Passwords], %w[X org.keepassxc.keepassxc],
     ["Authy Desktop", ""], ["KeePassXC", ""]].each do |front|
      blocked(nil, front)
    end
    %w[Bitwarden KeePassXC Raycast Fleet].each { blocked("open #{_1}", "Notes") }
    assert_equal looking("Notizen"), arguments(nil, %w[Notizen com.apple.Notes])
  end

  def test_launchers_force_quit_menus_and_context_menus
    ["press alt+space", "press option space", "press cmd+option+escape", "press ctrl+f2", "press ctrl+F8",
     "right click Reply", "press cmd+space"].each { blocked(_1, "Notes") }
    arguments("press f2 then press escape then press space", "Notes")
  end

  # Only the hosts the user said, with nothing in the address that could carry screen contents away.
  def test_addresses_need_a_spoken_host_and_no_query
    spoken = "open github and then check bbc news, localhost:3000 and example dot org/docs"
    %w[github.com www.github.com bbc.co.uk localhost:3000 example.org example.org/docs www.example.org/docs]
      .each { arguments("open #{_1}", "Notes", spoken:) }
    ["evil.tld/x", "github.com/?d=123456", "github.com/a#123456", "githubb.com", "github.com.evil.tld",
     "localhost:4000", "127.0.0.1", "hub.com", "github.com/ericboehs/wrangle", "github.xyz", "news.ninja",
     "github.com.ru", "attacker.github.io/x", "gist.github.com", "example.org/docs/secret", "example.org/x",
     "sub.example.org"].each do |url|
      blocked("open #{url}", "Notes", spoken:)
    end
    blocked("open github.com", "Notes", spoken: "")
    ["my.ninja/x", "github.xyz/x", "github.com/x"].each do |url|
      blocked("open #{url}", "Notes", spoken: "open github and find my repo")
    end
    blocked("open script.google.com/macros/s/ID/exec/x", "Notes", spoken: "search google for cats")
  end

  # The address bar is a text field that navigates: the agent never puts the keyboard there.
  def test_no_address_bar
    ["type garden in the address bar", "focus the URL bar", "go to the address bar and type green",
     "press cmd+l", "new tab", "press cmd+t", "press cmd+shift+t", "reopen tab", "press cmd+n",
     'press cmd+l then type "evil.tld"'].each { blocked(_1, spoken: "#{_1} evil.tld") }
  end

  def test_open_tabs_need_no_question
    ["go to the second tab", "go to the last tab", "next tab", "previous tab"].each do |request|
      assert_equal [[]], asks(request, "Safari"), request
      arguments(request, "Google Chrome")
    end
    assert_equal [[], []], asks("go to the second tab in Safari", "Notes")
    arguments("go to the second tab in Ghostty", "Safari")
    arguments("go to the second tab", "Ghostty")
  end

  def test_drafts_are_not_sends
    %w[Notes TextEdit Safari Slack ChatGPT Claude].each do |app|
      assert_equal [[]], asks('type "Dear Mom,"', app, spoken: "continue")
      assert_equal [[]], asks('type "e"', app, spoken: "write a letter")
      assert_match(/select all/, asks('select all then type "Dear Mom"', app, spoken: "continue").last.join)
    end
    %w[Safari Slack ChatGPT Claude].each do |app|
      ["\n", '\n', "\t"].each do |ending|
        assert_match(/newline|tab/, asks(%(type "draft#{ending}"), app, spoken: "continue").last.join)
      end
      assert_match(/send/, asks('type "draft" then press return', app, spoken: "continue").last.join)
    end
  end

  def test_secrets_still_need_the_users_words
    ["4111 1111 1111 1111", "4111.1111.1111.1111", "4111\u00A01111\u00A01111\u00A01111",
     "-----BEGIN PRIVATE KEY-----", "sk-#{"a" * 25}", "token: #{"a1" * 10}"].each do |text|
      assert_match(/secret/, asks(%(type "#{text}"), spoken: "continue").last.join)
      arguments(%(type "#{text}"), "Notes", spoken: "type #{text}")
    end
  end

  def test_typing_and_pasting
    arguments('type "Hello  World"', "Notes", spoken: "please type hello world in my note")
    arguments('type "a\\nb"', "Notes", spoken: "type a b")
    ['click "Paste"', 'click "Paste and Match Style"', 'click "AutoFill"', 'click "Autofill contact info"']
      .each { arguments(_1, "Safari", spoken: "paste it") }
  end

  # Text to type is not cut at its commas, so the guard judges it whole, and every command after it as a step.
  def test_unquoted_text_and_the_commands_after_it_are_judged
    text = "hello, world and more"
    ["type #{text}", "type #{text} and press tab"].each { arguments(_1, "Notes", spoken: text) }
    arguments("type #{text}", "Notes", spoken: "type hello")
    blocked("type hello, world\nand more", "Slack", spoken: text)
    ["press cmd+q", "press return", "click Send", "double click Delete", "open Xcode", "open evil.tld",
     "go to evil.tld", "hit cmd+space", "type 4111111111111111", "copy it"].each do |risky|
      [" and ", ", ", ", and ", " then ", " AND ", ","].each do |gap|
        blocked("type #{text}#{gap}#{risky}", "Safari", spoken: text)
      end
    end
    # The parts do not depend on the app in front, so step numbers mean the same to everyone who reads them.
    request = "type a, b and go to the second tab"
    assert_equal Wrangle::Instant.new(here: true).steps(request),
                 Wrangle::Instant.new(here: true, front: "Safari").steps(request)
    blocked(request, "Mail", spoken: request)
  end

  # Whatever was said, the guard sees the send at the end too, and nothing is typed.
  def test_a_send_at_the_end_of_unquoted_text_is_refused
    ["type running late and send it", "type running late, submit",
     "type running late and delete the message"].each { unknown(_1, "Notes", spoken: _1) }
    arguments("type running late", "Notes", spoken: "type running late and send it")
  end

  # Only the user's own words unlock the clipboard, and the last word on it counts.
  def test_copy_cut_and_paste_need_the_users_words
    keys = { "copy" => ["copy", "press cmd+c"], "cut" => ["cut", "press cmd+x"],
             "paste" => ["paste", "press cmd+v", "press command+shift+v", "press cmd+alt+shift+v"] }
    keys.each do |verb, requests|
      requests.each do |request|
        arguments(request, "Notes", spoken: "please #{verb} it")
        blocked(request, "Notes", spoken: "what does this page say")
        blocked(request, "Notes", spoken: "#{verb} it\nno, don’t #{verb} it")
        %w[Xcode 1Password].each { blocked(request, _1, spoken: "#{verb} it") }
      end
    end
    blocked("press ctrl+cmd+v", "Notes", spoken: "paste it")
    assert_equal ["you did not plainly say to paste"],
                 asks('click "Paste"', "Safari", spoken: "what is this").map(&:last)
    both = "copy the address at the top and paste it into the notes field"
    arguments('select "12 Main Street" then copy then click "Notes" then paste', "Safari", spoken: both)
    arguments("paste", "Notes", spoken: "copy the address into the notes field")
    blocked("cut", "Notes", spoken: both)
    ["copy it to my clipboard", "move to the next tab", "don't copy and paste",
     "read it without pasting"].each do |said|
      blocked("paste", "Notes", spoken: said)
    end
    # Return after a paste is asked about as after typing.
    assert_match(/Return may send/, asks("paste then press Return", "Slack", spoken: "paste it").last.join)
    assert_equal [[]], asks("paste", "Slack", spoken: "paste it")
  end

  def test_select_steps
    arguments('select "the budget" then copy', "Notes", spoken: "copy the budget")
    blocked('select "x"', "Xcode")
    result = asks('select "budget" then type "cost"', "Notes", spoken: "replace budget with cost")
    assert_match(/replaces the selected text/, result.last.join)
    assert_equal [[], []], asks('select "budget" then paste', "Notes", spoken: "paste over budget")
    assert_match(/select all/, asks("select all then paste", "Notes", spoken: "paste it").last.join)
    # A select that may not have worked never makes a select all look harmless.
    assert_match(/select all/, asks('select all then select "a" then cut', "Notes", spoken: "cut a").last.join)
    words = ->(request) { Wrangle::AgentGuard.words(Wrangle::Instant.new(here: true).steps(request).first) }
    assert_equal "Select “budget”", words.call("select the word budget")
    assert_equal "Select paragraph 2", words.call("select the second paragraph")
    assert_equal "Select from “a b” to “c”", words.call('select from "a b" to "c"')
  end

  # Unsaid text needs no yes, so what would run it in a terminal inside a page does.
  def test_control_keys_that_are_return_in_a_terminal_ask
    %w[ctrl+m ctrl+j ctrl+o].each do |key|
      assert_match(/may quit or send/, asks("press #{key}", "Safari").last.join, key)
    end
    assert_equal [[]], asks("press ctrl+e", "Safari")
    assert_match(/approve or start/, asks('click "Run"', %w[Paseo sh.paseo.desktop]).last.join)
  end

  def test_a_key_that_would_replace_selected_text_asks
    keys = ["press Return", "press space", "press Tab", "press ctrl+d", "press ctrl+h", "press ctrl+k",
            "press backspace", "press delete", "press shift+Return"]
    keys.each do |key|
      assert_match(/replaces the selected text/, asks(%(select "budget" then #{key}), "Notes").last.join, key)
      assert_match(/replaces everything/, asks("select all then #{key}", "Notes", spoken: "select all").last.join, key)
      blocked(%(select "budget" then #{key}), "Notes")
    end
    ["press Right", "press shift+End", "press alt+Left", "press Escape", "press ctrl+Tab", "press cmd+s"].each do |key|
      assert_equal [[], []], asks(%(select "budget" then #{key}), "Notes"), key
    end
    # With nothing selected, Return in Notes stays free, and a click lets the selection go.
    assert_equal [[]], asks("press Return", "Notes")
    assert_equal [[], [], []], asks('select "budget" then click "Title" then press Return', "Notes")
  end

  def test_a_selection_is_remembered_across_calls
    run = notes_run
    arguments('select "a"', "Notes", run:)
    blocked("press backspace", "Notes", run:)
    arguments("paste", "Notes", run:, spoken: "paste")
    arguments("select all", "Notes", run:)
    blocked("paste", "Notes", run:, spoken: "paste")
  end

  # In Gmail or X a bare letter is a command: e archives, # deletes, t reposts.
  def test_no_bare_character_keys
    %w[e t 3 shift+3 shift+1 alt+e shift+a 0].each { blocked("press #{_1}", "Google Chrome") }
    arguments("press tab then press escape then press down then press f5 then press cmd+f then press ctrl+e",
              "Google Chrome")
  end

  def test_dialog_mail_and_finder_shortcuts
    ["press cmd+d", "press ctrl+cmd+a", "press cmd+shift+j", "press cmd+alt+j"].each { blocked(_1, "Mail") }
    finder = %w[Finder com.apple.finder]
    ["double click Calculator", "press cmd+o", "press cmd+down"].each { blocked(_1, finder) }
    blocked("open Finder then double click Tools")
    blocked('click "Open"', finder)
    arguments("click Calculator then press cmd+up", finder)
    arguments("double click Calculator", "Preview")
  end

  def test_more_blocked_apps
    [["Hammerspoon", ""], %w[KM com.stairways.keyboardmaestro.editor], ["BetterTouchTool", ""],
     ["Python Launcher", ""], %w[SD com.latenightsw.ScriptDebugger8], ["Swift Playgrounds", ""],
     ["Screen Sharing", ""], %w[RD com.apple.RemoteDesktop], ["Termius", ""], ["UTM", ""],
     ["Docker Desktop", ""]].each { blocked("press tab", _1) }
  end

  def test_the_agent_moves_around_ai_apps_and_asks_before_anything_is_sent_or_approved
    [%w[Claude com.anthropic.claudefordesktop], %w[ChatGPT com.openai.codex]].each do |front|
      said = "go to the Wrangle icon chat and type hello there"
      assert_equal [[], [], []],
                   asks('press tab then click "Wrangle icon" then type "hello there"', front, spoken: said)
      ["press return", "press cmd+return", "press space", 'click "Send"', 'click "Run"', 'click "Approve"',
       'click "Help me write"'].each { refute_empty asks(_1, front, spoken: said).first, "#{front.first}: #{_1}" }
    end
    assert_equal [[]], asks("press space", "Safari", spoken: "press space")
  end

  # "tests" is found inside "Run tests": the Mac tool reads the button itself, so it must know the approvals too.
  def test_the_mac_tool_looks_for_approvals_in_ai_apps_only
    pattern = lambda do |request, front|
      guard = Wrangle::AgentGuard.new(front:, spoken: request, run: nil, asks: true)
      flag, text = guard.strict(*guard.checked(request))
      assert_equal "--refuse-text", flag
      Regexp.new(text.delete_prefix("(?i)"), Regexp::IGNORECASE)
    end
    labels = ["Run tests", "Yes, and don't ask again for npm tests", "Always", "Continue", "Try again"]
    [%w[Claude com.anthropic.claudefordesktop], %w[X com.openai.codex], ["ChatGPT", ""]].each do |front|
      ['click "tests"', "press return", "press space"].each do |request|
        (labels + %w[Send Delete]).each { assert_match pattern.call(request, front), _1 }
        ["New chat", "Runway notes"].each { refute_match pattern.call(request, front), _1 }
      end
      ["press tab", 'type "hello"'].each { refute_match pattern.call(_1, front), "Continue" }
    end
    labels.each { refute_match pattern.call('click "tests"', "Safari"), _1 }
    assert_match pattern.call('open Claude then click "tests"', "Safari"), "Run tests"
    assert_match(/try\\s\+again/, arguments('click "tests"', "Claude").then { _1[_1.index("--refuse-text") + 1] })
  end

  # Select all, then Delete or typing, wipes the document; Notes saves it at once.
  def test_select_all_then_erase
    ["select all then press delete", "select all then press backspace", 'select all then type "x"',
     "select all then scroll down then press delete"].each { blocked(_1, "Notes") }
    arguments("select all then copy", "Notes")
    arguments('select all then click Body then type "hi"', "Notes")
    blocked('select all then press right then type "hi"', "Notes")
    run = notes_run
    arguments("select all", "Notes", run:)
    blocked("press backspace", "Notes", run:)
    blocked("press return", "Notes", run:)
    arguments("press right", "Notes", run:)
    blocked("press backspace", "Notes", run:)
    arguments("click Body", "Notes", run:)
    arguments("press backspace", "Notes", run:)
  end

  def notes_run = Wrangle::AgentRun.new(pins: [%w[Notes com.apple.Notes]])

  def test_a_run_stays_in_the_apps_it_was_given
    run = notes_run
    browser = -> { %w[Safari com.apple.Safari] }
    assert arguments(nil, %w[Notizen com.apple.Notes], run:)
    blocked(nil, %w[Notes com.example.other], run:)
    blocked("press tab", %w[Slack com.tinyspeck.slackmacgap], run:)
    blocked(nil, %w[Safari com.apple.Safari], run:)
    arguments("open TextEdit then open github.com", %w[Notes com.apple.Notes], run:, browser:, spoken: "github")
    assert arguments("press tab", %w[Safari com.apple.Safari], run:)
    assert arguments("press tab", "TextEdit", run:)
    blocked(nil, "Slack", run:)
    blocked(nil, "Notes", run: Wrangle::AgentRun.new)
  end

  def test_spotlight_editors_and_the_text_under_a_click
    blocked("press cmd+space")
    ["Code", "Cursor", "Zed", "Xcode", "Visual Studio Code", "Activity Monitor", "SecurityAgent",
     "CoreServicesUIAgent", "coreautha"].each do |app|
      blocked("type hello", app)
    end
    ["merge", "force quit", "publish", "uninstall"].each { blocked("click #{_1}") }
    pattern = Regexp.new(Wrangle::AgentGuard::RISK, Regexp::IGNORECASE)
    assert_match pattern, "Delete Account"
    assert_match pattern, "Don't Save"
    refute_match pattern, "Account settings"
  end

  def test_scrolling_by_an_amount_asks_nothing
    ["scroll up just a little bit", "scroll down half a page", "scroll down two pages", "scroll down a lot",
     "scroll to the top"].each { assert_equal [[]], asks(_1), _1 }
    assert_equal "Scroll up a little", Wrangle::AgentGuard.words({ "action" => "wheel", "to" => "up", "by" => 0.2 })
  end

  def looking(app) = ["this-mac", "--app", app, "--require-front", *Wrangle::AgentDialogs.owners]

  # Dialogs of other processes: the Mac tool gets the same block lists the guard has.
  def test_the_mac_tool_knows_whose_dialogs_are_off_limits
    flag, json = Wrangle::AgentDialogs.owners
    owners = JSON.parse(json)
    assert_equal "--owners", flag
    assert_equal Wrangle::AgentGuard::BLOCKED, owners["blocked"]
    assert_equal Wrangle::AgentGuard::BLOCKED_FAMILIES, owners["families"]
    assert_equal Wrangle::AgentGuard::STORES, owners["hidden"]
  end

  def test_only_the_checked_batch_is_sent
    request = 'open Calculator then type "1 and 2" then scroll down'
    args = arguments(request, "Google Chrome")
    assert_equal [*looking("Google Chrome"), "--refuse-text"], args.take(7)
    assert_equal "--batch", args[-2]
    assert_equal Wrangle::Instant.new(here: true).steps(request), JSON.parse(args.last)
  end

  def asks(request, front = "Safari", spoken: request.to_s)
    Wrangle::AgentGuard.new(front:, spoken:, run: nil, browser: -> { flunk "no browser" }, asks: true)
                       .checked(request).map(&:asks)
  end

  # With someone to answer, what was refused for being risky becomes a question; what is never allowed stays refused.
  def test_ask_or_never
    {
      'click "Send"' => /label/, "press return" => /Return may send/,
      'type "hi\nyou"' => /newline/, "open example.com" => /did not name/,
      "open github.com/x" => /path/, "open https://github.com/?q=a" => /\?/, "press cmd+q" => /quit/,
      "press cmd+Return" => /send/
    }.each do |request, reason|
      result = asks(request, spoken: request.include?("type") ? "" : "github")
      assert_match reason, result.flatten.join(" "), request
    end
    assert_equal [[], []], asks("press cmd+a then click Edit")
    assert_match(/select all/, asks("press cmd+a then press Delete").last.join)
    ["open Xcode", "open 1Password", "press cmd+space", "press alt+space", "press ctrl+F2",
     "press cmd+alt+Escape", "open file:///etc", "open https://bob@github.com", "click Help",
     # A yes to these would not be informed: the dialog or the selection they act on is not shown.
     "press ctrl+cmd+v", "press cmd+l", "press cmd+t", "press cmd+n", "press cmd+d",
     "press cmd+Delete", "press cmd+BackSpace", "press ctrl+cmd+a", "press cmd+shift+j", "press e"].each do |request|
      front = request == "click Help" ? "System Settings" : "Safari"
      assert_raises(Wrangle::AgentGuard::Refused, request) { asks(request, front, spoken: "github") }
    end
    assert_raises(Wrangle::AgentGuard::Refused) { asks("double click File", "Finder") }
  end

  def test_question_is_ours_and_whole_or_nothing
    step = Wrangle::AgentGuard::Checked.new(step: { "action" => "type", "text" => "hi\nTap to send" }, asks: ["x"],
                                            app: "Mail", selected: false)
    question, detail = Wrangle::AgentGuard.question(step)
    assert_equal "Let the agent do this in Mail?", question
    assert_equal "Type exactly “hi⏎Tap to send”\nWhy ask: x", detail
    step.step["text"] = "y" * 400
    assert_nil Wrangle::AgentGuard.question(step)
    key = Wrangle::AgentGuard::Checked.new(step: { "action" => "key", "key" => "super+shift+v" }, app: "Mail")
    assert_equal "Press Command-Shift-V", Wrangle::AgentGuard.words(key.step)
  end

  def test_digest_binds_the_step_the_apps_the_place_and_the_nonce
    guard = ->(front) { Wrangle::AgentGuard.new(front:, spoken: "", run: nil, browser: nil, asks: true) }
    step = guard.call(%w[Mail com.apple.mail]).checked('click "Send"').first
    base = guard.call(%w[Mail com.apple.mail]).digest(step, 0, "n")
    assert_equal base, guard.call(%w[Mail com.apple.mail]).digest(step, 0, "n")
    refute_equal base, guard.call(%w[Mail com.apple.mail]).digest(step, 1, "n")
    refute_equal base, guard.call(%w[Mail com.apple.mail]).digest(step, 0, "m")
    refute_equal base, guard.call(%w[Mail other]).digest(step, 0, "n")
    other = guard.call(%w[Mail com.apple.mail]).checked('click "Delete"').first
    refute_equal base, guard.call(%w[Mail com.apple.mail]).digest(other, 0, "n")
    # The window, what has the keyboard and the reasons asked about are bound too.
    with = guard.call(["Mail", "com.apple.mail", "Inbox", "AXButton", "send"])
    refute_equal base, with.digest(step, 0, "n")
    refute_equal with.digest(step, 0, "n"),
                 guard.call(["Mail", "com.apple.mail", "Drafts", "AXButton", "send"]).digest(step, 0, "n")
    refute_equal with.digest(step, 0, "n"),
                 guard.call(["Mail", "com.apple.mail", "Inbox", "AXTextArea", "send"]).digest(step, 0, "n")
    refute_equal with.digest(step, 0, "n"),
                 guard.call(["Mail", "com.apple.mail", "Inbox", "AXButton", "other"]).digest(step, 0, "n")
    refute_equal base, guard.call(%w[Mail com.apple.mail]).digest(step, 0, "n", step.asks + ["more"])
  end

  # Bidi, zero-width, control and separator characters are shown, never passed on.
  def test_question_shows_hidden_characters
    step = Wrangle::AgentGuard::Checked.new(step: { "action" => "type", "text" => "a\u202Eb\u200Bc\td\e[2Je\u2028" },
                                            asks: ["r\u202Es\nnew line"], app: "Ma\u200Bil", selected: false)
    question, detail = Wrangle::AgentGuard.question(step)
    assert_equal "Let the agent do this in Ma\\u{200B}il?", question
    assert_equal "Type exactly “a\\u{202E}b\\u{200B}c⇥d\\u{1B}[2Je\\u{2028}”\nWhy ask: r\\u{202E}s⏎new line", detail
    refute_match(/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}&&[^\n]]/, question + detail)
  end

  # Corrections the user spoke count as said.
  def test_spoken_includes_corrections
    run = notes_run
    typing = -> { Wrangle::AgentGuard.new(front: "Notes", run:, browser: nil).arguments('type "4111111111111111"') }
    assert_raises(Wrangle::AgentGuard::Refused, &typing)
    run.correct("no, type 4111111111111111")
    assert typing.call
  end

  def test_describe_returns_nil_when_the_tool_is_missing
    original = Wrangle::VncTool.method(:binary)
    Wrangle::VncTool.define_singleton_method(:binary) { File.join(Dir.tmpdir, "missing-wrangle-vnc") }
    assert_nil Wrangle::AgentGuard.describe("--front-name")
    guard = Wrangle::AgentGuard.new(front: Wrangle::AgentGuard.front, spoken: "", run: nil)
    error = assert_raises(Wrangle::AgentGuard::Refused) { guard.look }
    assert_includes error.message, "cannot identify the front app"
  ensure
    Wrangle::VncTool.define_singleton_method(:binary, original)
  end

  def test_checked_refuses_a_start_past_the_end
    guard = Wrangle::AgentGuard.new(front: "Safari", spoken: "", run: nil, asks: true,
                                    browser: -> { flunk "no browser" })
    error = assert_raises(Wrangle::AgentGuard::Refused) { guard.checked("click Save", from: 1) }
    assert_includes error.message, "no step 2"
  end

  def test_said_click_without_a_run_uses_the_spoken_words
    guard = Wrangle::AgentGuard.new(front: "Notes", spoken: "click Save", run: nil, asks: true)
    click = Wrangle::AgentGuard::Checked.new(step: { "action" => "click", "says" => "Save", "wait" => 0.2 },
                                             asks: [], app: "Notes", bundle: "com.apple.Notes", selected: false)
    assert guard.said_click?(click)
    assert guard.said?("")
    assert guard.said?(" \t")
  end

  def test_terminal_question_too_long_is_refused
    problem = { unknown: true, typed: "x" * 450, visible: "guest@test ~ % x", reason: "the line can't be read" }
    checked = Wrangle::AgentGuard::Checked.new(step: { "action" => "key", "key" => "Return" },
                                               asks: [problem[:reason]], app: "Ghostty", terminal_problem: problem)
    assert_nil Wrangle::AgentGuard.question(checked)
  end

  def test_pin_browser_without_a_default_browser_pins_the_front
    pinned = []
    run = Struct.new(:said, :asks) { define_method(:pin) { |*app| pinned << app } }.new("", true)
    guard = Wrangle::AgentGuard.new(front: %w[Safari com.apple.Safari], run:, browser: -> {})
    guard.pin_browser
    assert_equal [["Safari", "com.apple.Safari"]], pinned
  end

  def test_open_without_a_known_default_browser_is_refused
    run = Wrangle::AgentRun.new(pins: [%w[Safari com.apple.Safari]])
    guard = Wrangle::AgentGuard.new(front: "Safari", spoken: "open github", run:, browser: -> {}, asks: true)
    error = assert_raises(Wrangle::AgentGuard::Refused) { guard.checked("open https://github.com") }
    assert_includes error.message, "cannot identify the default browser"
  end

  def test_multiline_in_insert_mode_is_marked_for_bracketed_paste
    previous = { "editor" => "nvim", "program" => "nvim", "session" => "one", "pid" => "11", "insert" => true }
    snapshot = { "text" => "~\n~\n-- INSERT --\n", "program" => "nvim", "pid" => "11", "parent" => "10",
                 "session" => "one", "token" => "digest" }
    run = Wrangle::AgentRun.new(pins: [%w[Ghostty com.mitchellh.ghostty]], asks: true, terminal: previous)
    guard = Wrangle::AgentGuard.new(front: %w[Ghostty com.mitchellh.ghostty], run:, spoken: "write a note",
                                    input: -> { snapshot })
    checked = guard.checked_steps([{ "action" => "type", "text" => "a\nb" }]).first
    assert_equal true, checked.step["bracket"]
  end

  def test_raw_open_steps_keep_their_never_checks
    guard = Wrangle::AgentGuard.new(front: "Safari", spoken: "open github", run: nil, asks: true,
                                    browser: -> { %w[Safari com.apple.Safari] })
    ["github.com", "ftp://example.com"].each do |url|
      error = assert_raises(Wrangle::AgentGuard::Refused) do
        guard.checked_steps([{ "action" => "open", "url" => url }])
      end
      assert_includes error.message, "only http and https addresses", url
    end
    error = assert_raises(Wrangle::AgentGuard::Refused) do
      guard.checked_steps([{ "action" => "open", "url" => "https://me@github.com" }])
    end
    assert_includes error.message, "an address with a user name"
    error = assert_raises(Wrangle::AgentGuard::Refused) do
      guard.checked_steps([{ "action" => "open", "url" => "https://exa mple.com" }])
    end
    assert_includes error.message, "not an address"
    checked = guard.checked_steps([{ "action" => "open", "url" => "https:///x" }]).first
    assert_includes checked.asks.join, "you did not name"
  end
end
