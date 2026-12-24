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
    @command.define_singleton_method(:bundle) { "/tmp/Wrangle Voice.app" }
    @command.define_singleton_method(:prepare) { nil }
    @command.define_singleton_method(:exec) { |*args| args }
    @command.define_singleton_method(:relay) { "/fake/relay" }
  end

  def test_launch_passes_the_interpreter_and_options_literally
    text = 'type "--dry-run; $foo"'
    assert_equal ["/usr/bin/open", "-n", @command.bundle, "--args", "--speech", "parakeet", *agents,
                  "--ruby", RbConfig.ruby,
                  "--wrangle", Wrangle::VoiceCommand::EXE, "--key", "ctrl+option+space", "--dry-run", "--heard", text],
                 @command.run(["--heard", text, "--dry-run"])
    assert_equal ["--key", "cmd+k"], @command.run(%w[--key cmd+k]).last(2)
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

  # Stubbed: the test must not depend on whether this machine has the relay.
  def agents = ["--agents", "/fake/relay", ENV.fetch("PATH", "")]

  def test_agents_relay_and_quiet_answers_are_passed_ahead_of_the_interpreter
    assert_equal [*agents, "--no-speak", "--ruby"], @command.run(%w[--no-speak])[6, 5]
    refute_includes @command.run([]), "--no-speak"
  end

  def test_only_opted_in_live_runs_pass_pi_and_the_shell_path
    assert_equal ["--agent", Wrangle::AgentCommand.binary, ENV.fetch("PATH"), "test/model"],
                 @command.run(%w[--agent --agent-model test/model]).last(4)
    refute_includes @command.run(%w[--dry-run --agent]), "--agent"
    assert_equal ["--agent", Wrangle::AgentCommand.binary, ENV.fetch("PATH"), "", "--agent-direct"],
                 @command.run(%w[--agent-direct]).last(5)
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
    assert_equal ["--args", "--speech", "apple", "--keep", File.expand_path("~/voice-kept"), "--agents"],
                 @command.run(%w[--speech apple --keep ~/voice-kept])[3, 6]
    assert_output(nil, /invalid argument: --speech whisper/) { assert_equal 2, @command.run(%w[--speech whisper]) }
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

  def test_unchanged_bundle_is_not_rebuilt_or_signed_again
    Dir.mktmpdir do |dir|
      command = Object.new.extend(Wrangle::VoiceCommand)
      command.singleton_class.send(:public, :bundle)
      command.define_singleton_method(:signing_identity) { "-" }
      calls = []
      command.define_singleton_method(:run!) do |*args|
        calls << args.first
        next unless args.first == Wrangle::SwiftTool::SWIFT

        binary = File.join(args.last, "release/wrangle-voice")
        FileUtils.mkdir_p(File.dirname(binary))
        FileUtils.touch(binary)
        File.chmod(0o755, binary)
      end
      2.times { command.bundle(dir) }
      assert_equal [Wrangle::SwiftTool::SWIFT, "/usr/bin/codesign"], calls
    end
  end

  # Neither build can end up as the other: apart in folder, cache, name and identifier, and checked once built.
  def test_a_test_build_is_kept_apart_from_the_app
    Dir.mktmpdir do |dir|
      command = Object.new.extend(Wrangle::VoiceCommand)
      command.singleton_class.send(:public, :bundle)
      command.define_singleton_method(:signing_identity) { "-" }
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
      assert_includes plists[0], "<string>com.ericboehs.wrangle.voice</string>"
      assert_includes plists[1], "<string>com.ericboehs.wrangle.voice.test</string>"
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

  def test_the_app_has_its_icon_and_a_refused_certificate_still_signs_it
    Dir.mktmpdir do |dir|
      command = Object.new.extend(Wrangle::VoiceCommand)
      command.singleton_class.send(:public, :bundle)
      command.define_singleton_method(:signing_identity) { "Apple Development: A (1)" }
      signed = []
      command.define_singleton_method(:run!) do |*args|
        if args.first == Wrangle::SwiftTool::SWIFT
          binary = File.join(args.last, "release/wrangle-voice")
          FileUtils.mkdir_p(File.dirname(binary))
          FileUtils.touch(binary)
        else
          signed << args[3]
          raise Wrangle::DriverError, "no" unless args[3] == "-"
        end
      end
      app = nil
      assert_output(nil, /permissions again/) { app = command.bundle(dir) }

      assert_equal ["Apple Development: A (1)", "-"], signed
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
