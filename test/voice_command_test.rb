# frozen_string_literal: true

require "test_helper"

class VoiceCommandTest < Minitest::Test
  def setup
    super
    @command = Object.new.extend(Wrangle::VoiceCommand)
    @command.singleton_class.send(:public, :run)
    @command.define_singleton_method(:mac?) { true }
    @command.define_singleton_method(:linux?) { false }
    @command.define_singleton_method(:macos_version) { "26.0" }
    @command.define_singleton_method(:bundle) { |test: false| "/tmp/Wrangle Voice#{" Test" if test}.app" }
    @command.define_singleton_method(:prepare) { nil }
    @command.define_singleton_method(:exec) { |*args| args }
  end

  # Never what to run: any program can start the app with arguments of its own.
  def test_launch_passes_options_literally_and_no_program
    text = 'type "--dry-run; $foo"'
    assert_equal ["/usr/bin/open", "-n", @command.bundle, "--args", "--speech", "parakeet",
                  "--key", "ctrl+option+space", "--dry-run", "--heard", text],
                 @command.run(["--heard", text, "--dry-run"])
    assert_output(nil, /--heard needs/) { assert_equal 2, @command.run(["--heard", text]) }
    assert_equal ["--heard", text], @command.run(["--heard", text, "--test-build"]).last(2)
    assert_equal ["--key", "cmd+shift+k"], @command.run(%w[--key cmd+shift+k]).last(2)
    assert_includes @command.run(%w[--no-early-open]), "--no-early-open"
  end

  # Whoever starts the app picks the shortcut, so it can never be one that typing presses.
  def test_a_shortcut_that_typing_presses_is_refused
    %w[space e shift+e option+shift+e cmd+k ctrl+control+e].push("").each do |chord|
      assert_output(nil, /use Control or Command with another modifier/) do
        assert_equal 2, @command.run(["--key", chord])
      end
    end
    %w[ctrl+option+space Control+Alt+Space cmd+shift+e].each { assert_equal _1, @command.run(["--key", _1]).last }
  end

  def test_audio_files_go_in_full_with_their_waits_to_a_test_build_only
    built = []
    @command.define_singleton_method(:bundle) do |test: false|
      built << test
      "/tmp/x.app"
    end
    assert_output(nil, /--audio needs --test-build/) { assert_equal 2, @command.run(%w[--audio a.wav]) }
    assert_empty built
    @command.run([])
    @command.run(%w[--test-build])
    assert_equal [false, true], built
    assert_equal ["--audio", "#{File.expand_path("a.wav")},question,/tmp/yes.wav,pause:2"],
                 @command.run(%w[--test-build --audio a.wav --audio question --audio /tmp/yes.wav
                                 --audio pause:2]).last(2)
    assert_output(nil, /not both/) { assert_equal 2, @command.run(%w[--audio a.wav --heard hi]) }
    assert_output(nil, /invalid argument/) { assert_equal 2, @command.run(["--audio", "a,b.wav"]) }
  end

  def test_only_opted_in_live_runs_have_the_agent
    assert_equal "--no-speak", @command.run(%w[--no-speak]).last
    refute_includes @command.run([]), "--no-speak"
    refute_includes @command.run([]), "--no-echo-filter"
    assert_equal "--no-echo-filter", @command.run(%w[--no-echo-filter]).last
    refute_includes @command.run([]), "--careful-clicks"
    assert_includes @command.run(%w[--careful-clicks]), "--careful-clicks"
    refute_includes @command.run([]), "--mouse"
    assert_equal "--mouse", @command.run(%w[--mouse]).last
    assert_equal %w[--agent test/model], @command.run(%w[--agent --agent-model test/model]).last(2)
    refute_includes @command.run(%w[--dry-run --agent-direct]).join(" "), "--agent"
    assert_equal ["--agent", "", "--agent-direct"], @command.run(%w[--agent-direct]).last(3)
    assert_output(nil, /usage/) { assert_equal 2, @command.run(%w[--agent-model test/model]) }
  end

  def test_transcription_never_opens_the_app
    binary = File.join(@command.bundle, Wrangle::VoiceCommand::BINARY)
    assert_equal [binary, "--speech", "parakeet", "--transcribe", "my file.wav"],
                 @command.run(["--transcribe", "my file.wav"])
    assert_equal [binary, "--speech", "apple", "--no-vocabulary", "--transcribe", "a.wav"],
                 @command.run(%w[--speech apple --no-vocabulary --keep k --transcribe a.wav])
  end

  def test_speech_engine_and_kept_recordings
    assert_equal ["--args", "--speech", "apple", "--keep", File.expand_path("~/voice-kept"), "--key"],
                 @command.run(%w[--speech apple --keep ~/voice-kept])[3, 6]
    assert_output(nil, /invalid argument: --speech whisper/) { assert_equal 2, @command.run(%w[--speech whisper]) }
  end

  def test_only_a_launch_starts_the_pointer_overlay
    prepared = 0
    @command.define_singleton_method(:prepare) { prepared += 1 }
    capture_io { @command.run(["--build-only"]) }
    @command.run(%w[--transcribe a.wav])
    assert_equal 0, prepared
    @command.run([])
    assert_equal 1, prepared
  end

  def test_build_only_help_and_unsupported_host
    assert_output("#{@command.bundle}\n") { assert_equal 0, @command.run(["--build-only"]) }
    @command.singleton_class.remove_method(:mac?)
    @command.define_singleton_method(:mac?) { false }
    assert_output(/--transcribe/) { assert_equal 0, @command.run(["--help"]) }
    assert_output(nil, /macOS/) { assert_equal 5, @command.run([]) }
  end

  def test_older_macos_is_told_before_any_build
    @command.singleton_class.remove_method(:macos_version)
    @command.define_singleton_method(:macos_version) { "15.4" }
    @command.define_singleton_method(:bundle) { flunk "built on macOS 15" }
    assert_output(nil, /requires macOS 26 or later; this Mac runs 15\.4/) { assert_equal 5, @command.run([]) }
    assert_output(nil, /macOS 26/) { assert_equal 5, @command.run(["--build-only"]) }
  end

  # Builds in a temporary folder, with nothing compiled or sealed for real.
  def builder(identity = "-")
    command = Object.new.extend(Wrangle::VoiceCommand)
    command.singleton_class.send(:public, :bundle)
    command.define_singleton_method(:signing_identity) { identity }
    command.define_singleton_method(:seal) { |path = nil| { ruby: "a&b", path: path || "/bin", files: @files || {} } }
    command.define_singleton_method(:intact?) { |_| !@broken }
    command.define_singleton_method(:remind) { |_| nil }
    command
  end

  # Whatever is in these files is about to get the app's permissions.
  def test_a_build_says_what_changed_since_the_last
    Dir.mktmpdir do |dir|
      command = builder
      seal = { files: { "/gem/lib" => "a", "/bin/tool-1" => "b" }, tools: { "tool" => "/bin/tool-1" } }
      # Silence would look like "nothing changed".
      assert_nil command.changes(dir, seal)
      assert_output(nil, /no earlier build to compare with/) { command.say_changes(nil) }
      FileUtils.mkdir_p(File.join(dir, "Contents"))
      File.write(File.join(dir, "Contents/Info.plist"), command.info(seal, false))
      assert_empty command.changes(dir, seal)
      changed = command.changes(dir, seal.merge(files: { "/gem/lib" => "x", "/bin/tool-1" => "x", "/new" => "n" }))
      assert_equal ["/gem/lib", "/bin/tool-1 (a compiled tool, though its source is the same)", "/new"], changed
      assert_output(nil, %r{Changed since the last build.*\n  /gem/lib\n}) { command.say_changes(changed) }
      assert_silent { command.say_changes([]) }
    end
  end

  def test_the_old_apps_permissions_are_mentioned_once_and_left_alone
    Dir.mktmpdir do |dir|
      command = Object.new.extend(Wrangle::VoiceCommand)
      command.define_singleton_method(:run!) { |*| flunk "ran something" }
      assert_output(nil, /tccutil reset All com.ericboehs.wrangle.voice$/) { command.remind(dir) }
      assert_silent { command.remind(dir) }
    end
  end

  # A change of the gem or of Ruby builds it again, and so does an app that is no longer as it was signed.
  def test_only_an_unchanged_whole_bundle_is_not_rebuilt_or_signed_again
    Dir.mktmpdir do |dir|
      command = builder
      calls = []
      command.define_singleton_method(:run!) do |*args|
        calls << args.first
        next unless args.first == Wrangle::SwiftTool::SWIFT

        binary = File.join(args.last, "release/wrangle-voice")
        FileUtils.mkdir_p(File.dirname(binary))
        FileUtils.touch(binary)
        File.chmod(0o755, binary)
      end
      build = [Wrangle::SwiftTool::SWIFT, "/usr/bin/codesign"]
      app = nil
      assert_output(nil, /\ABuilding.*no earlier build.*\n\z/) { app = 2.times.map { command.bundle(dir) }.last }
      assert_equal build, calls
      assert_includes File.read(File.join(app, "Contents/Info.plist")),
                      '<key>WrangleSeal</key><string>{"ruby":"a&amp;b","path":"/bin","files":{}}</string>'
      command.instance_variable_set(:@files, { "/gem/lib" => "other" })
      assert_output(nil, %r{Changed since the last build.*/gem/lib}m) { 2.times { command.bundle(dir) } }
      assert_equal build * 2, calls
      command.instance_variable_set(:@broken, true)
      command.bundle(dir)
      assert_equal build * 3, calls
    end
  end

  # Neither build can end up as the other: apart in folder, cache, name and identifier, and checked once built.
  def test_a_test_build_is_kept_apart_from_the_app
    Dir.mktmpdir do |dir|
      command = builder
      command.define_singleton_method(:say_changes) { |_| nil }
      builds = []
      stale = false
      command.define_singleton_method(:run!) do |*args|
        next unless args.first == Wrangle::SwiftTool::SWIFT

        builds << args
        binary = File.join(args.last, "release/wrangle-voice")
        FileUtils.mkdir_p(File.dirname(binary))
        File.write(binary, args.include?("-DWRANGLE_VOICE_TEST") ^ stale ? "x WRANGLE VOICE TEST BUILD x" : "x")
        File.chmod(0o755, binary)
      end
      app = command.bundle(File.join(dir, "a"))
      test = command.bundle(File.join(dir, "b"), test: true)
      assert_equal(["Wrangle Voice.app", "Wrangle Voice Test.app"], [app, test].map { File.basename(_1) })
      assert_equal([false, true], builds.map { _1.include?("-DWRANGLE_VOICE_TEST") })
      plists = [app, test].map { File.read(File.join(_1, "Contents/Info.plist")) }
      assert_includes plists[0], "<string>com.ericboehs.wrangle.voice2</string>"
      assert_includes plists[1], "<string>com.ericboehs.wrangle.voice2.test</string>"
      # Even in the same folder the one is never taken for the other, and a stale cache is caught before it replaces.
      command.bundle(File.join(dir, "a"), test: true)
      assert_equal 3, builds.size
      command.bundle(File.join(dir, "a"))
      stale = true
      File.write(File.join(dir, "a/digest"), "old")
      error = assert_raises(Wrangle::DriverError) { command.bundle(File.join(dir, "a")) }
      assert_match(/the build is a test build/, error.message)
      refute_includes File.binread(File.join(app, Wrangle::VoiceCommand::BINARY)), "TEST BUILD"
    end
  end

  # Plain commands ask about every label the agent's guard asks about; the source holds the marker the build checks.
  def test_the_app_knows_the_guards_words_and_the_test_marker
    risk = File.read(File.join(Wrangle::VoiceCommand::ROOT, "Sources/VoiceCore/Risk.swift"))
    list = risk[/static let words = \[(.*?)\]\n/m, 1]
    missing = Wrangle::AgentGuard::WORDS.reject { list.include?("\"#{_1}\"") }
    assert_empty missing
    words = ->(name) { risk[/static let #{name}(?:: Set<String>)? = \[(.*?)\]\n/m, 1].scan(/"([^"]+)"/).flatten }
    assert_equal Wrangle::AgentAiApps::AI_APPROVAL_WORDS, words.call("approvals")
    assert_equal Wrangle::AgentAiApps::AI_APPS, words.call("ais") + words.call("aiBundles")
    app = File.read(File.join(Wrangle::VoiceCommand::ROOT, "Sources/wrangle-voice/App.swift"))
    assert_includes app, Wrangle::VoiceCommand::TEST_MARK
  end

  def test_each_session_counts_as_input_before_watching_for_more
    app = File.read(File.join(Wrangle::VoiceCommand::ROOT, "Sources/wrangle-voice/App.swift"))
    start = app[/private func startSession\(\) \{(.*?)inputWatch.start/m, 1]
    assert_includes start, "lastInput = Date()"
  end

  def test_linux_and_the_mac_ignore_the_same_sounds_and_phrases
    session = File.read(File.join(Wrangle::VoiceCommand::ROOT, "Sources/VoiceCore/Session.swift"))
    words = session[/static let fillers = \[(.*?)\]\n/m, 1]
    assert_equal Wrangle::Spoken::FILLERS, words.scan(/"([^"]+)"/).flatten
  end

  # No names of controls are read in the apps the agent may never look at.
  def test_the_app_knows_the_password_managers
    names = File.read(File.join(Wrangle::VoiceCommand::ROOT, "Sources/VoiceCore/ScreenNames.swift"))
    list = names[/static let stores: Set<String> = \[(.*?)\]\n/m, 1]
    assert_equal Wrangle::AgentGuard::STORES, list.scan(/"([^"]+)"/).flatten
  end

  def test_the_app_has_its_icon_and_a_refused_certificate_still_signs_it
    Dir.mktmpdir do |dir|
      command = builder("Apple Development: A (1)")
      signed = []
      command.define_singleton_method(:run!) do |*args|
        if args.first == Wrangle::SwiftTool::SWIFT
          binary = File.join(args.last, "release/wrangle-voice")
          FileUtils.mkdir_p(File.dirname(binary))
          FileUtils.touch(binary)
        else
          signed << args.values_at(3, 7)
          raise Wrangle::DriverError, "no" unless args[7] == "-"
        end
      end
      app = nil
      assert_output(nil, /permissions again/) { app = command.bundle(dir) }

      assert_equal [["runtime", "Apple Development: A (1)"], %w[runtime -]], signed
      %w[AppIcon.icns MenuBarIcon.png HudBase.png HudHat.png].each do |picture|
        assert_path_exists File.join(app, "Contents/Resources", picture)
      end
    end
  end

  def test_the_command_line_can_sign_the_app_too
    %i[sign signing_identity].each { assert_respond_to_private Wrangle::VoiceCommand, _1 }
  end

  private

  def assert_respond_to_private(receiver, name) = assert(receiver.respond_to?(name, true), "no #{name}")
end
