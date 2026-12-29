# frozen_string_literal: true

require "digest"
require "open3"
require "optparse"
require "tmpdir"

module Wrangle
  # Signs the built app. macOS keeps the permissions it gave across rebuilds when a certificate signs it; an
  # ad-hoc signature ("-") is new on every build, so they would all have to be given again. With the hardened runtime
  # no DYLD_ variable, foreign library or debugger gets into the app, which has the permissions itself; that needs the
  # microphone named as an entitlement.
  module VoiceSigning
    SIGN = ["/usr/bin/codesign", "--force", "--options", "runtime", "--entitlements",
            File.expand_path("../../voice/Wrangle.entitlements", __dir__), "--sign"].freeze

    def sign(app)
      identity = signing_identity
      run!(*SIGN, identity, app)
    rescue DriverError => e
      raise if identity == "-"

      warn "signing with #{identity} failed, so macOS will ask for permissions again: #{e.message}"
      run!(*SIGN, "-", app)
    end

    # Whether the app is still as it was signed.
    def intact?(app)
      Open3.capture2e("/usr/bin/codesign", "--verify", "--strict", app).last.success?
    end

    # WRANGLE_SIGN_IDENTITY, else the first Apple Development certificate, else ad-hoc.
    def signing_identity
      chosen = ENV["WRANGLE_SIGN_IDENTITY"].to_s
      return chosen unless chosen.empty?

      found, status = Open3.capture2e("/usr/bin/security", "find-identity", "-v", "-p", "codesigning")
      (status.success? && found[/"(Apple Development: [^"]+)"/, 1]) || "-"
    rescue SystemCallError
      "-"
    end
  end

  # Builds the app once per version of its sources and of what it may run (VoiceSealing).
  module VoiceBuilding
    include VoiceSealing

    ROOT = File.expand_path("../../voice", __dir__)
    BINARY = "Contents/MacOS/wrangle-voice"
    # Only a test build has these words in it, hears audio files, and starts a session by itself (App.swift).
    TEST_MARK = "WRANGLE VOICE TEST BUILD"
    TEST_FLAG = %w[-Xswiftc -DWRANGLE_VOICE_TEST].freeze

    # The test build has a folder, a build cache, a name and a bundle identifier of its own: it never replaces the app
    # people use, and nothing compiled for one is linked into the other.
    def bundle(dir = nil, test: false)
      dir ||= File.expand_path(test ? "../voice-test" : "../voice", SwiftTool.cache_dir)
      app = File.join(dir, test ? "Wrangle Voice Test.app" : "Wrangle Voice.app")
      stamp = File.join(dir, "digest")
      FileUtils.mkdir_p(dir)
      remind(dir) unless test
      File.open(File.join(dir, "build.lock"), "w") do |lock|
        lock.flock(File::LOCK_EX)
        built, path = File.file?(stamp) ? File.read(stamp).split("\n", 2) : nil
        seal = seal(path)
        key = build_key(seal, test)
        return app if File.executable?(File.join(app, BINARY)) && built == key && intact?(app)

        say_changes(changes(app, seal))
        build(dir, app, seal, test:)
        File.write(stamp, "#{key}\n#{seal[:path]}")
      end
      app
    end

    OLD_APPS = %w[com.ericboehs.wrangle.voice com.ericboehs.wrangle.voice.test].freeze

    # Said once. Never done for the user: they are their permissions.
    def remind(dir)
      said = File.join(dir, "old-permissions-said")
      return if File.exist?(said)

      warn "If you used Wrangle Voice 0.11.0 or earlier: it still has its permissions, and any program can use them " \
           "through an old copy. Take them back with\n#{OLD_APPS.map { "  tccutil reset All #{_1}" }.join("\n")}\n" \
           "This is said only once."
      File.write(said, "")
    end

    def say_changes(changes)
      unless changes
        return warn("Building Wrangle Voice with no earlier build to compare with, so what changed cannot be listed. " \
                    "If you have built it before, find out what became of that app before you use this one.")
      end
      return if changes.empty?

      warn "Building Wrangle Voice again. Changed since the last build, and about to get its permissions:\n" \
           "#{changes.map { "  #{_1}" }.join("\n")}\n" \
           "If you did not update or edit these, find out who did before you use the app."
    end

    def build_key(seal, test) = Digest::SHA256.hexdigest("#{"test " if test}#{source_key}#{JSON.generate(seal)}")

    def source_key
      digest = Digest::SHA256.new
      sources = "{*.icns,*.png,*.entitlements,Info.plist,Package.swift,Package.resolved," \
                "Sources/**/*.swift,Sources/CEcho/**/*}"
      Dir.glob(sources, File::FNM_DOTMATCH, base: ROOT).uniq.sort.each do |file|
        next unless File.file?(File.join(ROOT, file))

        digest << file << "\0" << File.binread(File.join(ROOT, file)) << "\0"
      end
      digest.hexdigest
    end

    def build(dir, app, seal, test: false)
      scratch = File.join(dir, ".build")
      run!(SwiftTool::SWIFT, "build", "-c", "release", *(TEST_FLAG if test), "--package-path", ROOT,
           "--scratch-path", scratch)
      Dir.mktmpdir("stage", dir) do |stage|
        staged = File.join(stage, File.basename(app))
        FileUtils.mkdir_p(File.dirname(File.join(staged, BINARY)))
        FileUtils.cp(File.join(scratch, "release/wrangle-voice"), File.join(staged, BINARY))
        check_flavour(File.join(staged, BINARY), test)
        File.write(File.join(staged, "Contents/Info.plist"), info(seal, test))
        resources = FileUtils.mkdir_p(File.join(staged, "Contents/Resources")).first
        FileUtils.cp(Dir.glob(File.join(ROOT, "*.{icns,png}")), resources)
        sign(staged)
        FileUtils.rm_rf(app)
        File.rename(staged, app)
      end
    end

    # Whatever the build cache did: an app that hears audio files is never put in the place of the real one.
    def check_flavour(binary, test)
      return if File.binread(binary).include?(TEST_MARK) == test

      raise DriverError, "the build is #{"not " if test}a test build; delete its .build folder and try again"
    end

    # The signature covers Info.plist, and with it what the app may run.
    def info(seal, test)
      sealed = "    <key>WrangleSeal</key><string>#{JSON.generate(seal).encode(xml: :text)}</string>\n"
      plist = File.read(File.join(ROOT, "Info.plist")).sub(%r{(?=</dict>\s*</plist>)}) { sealed }
      return plist unless test

      plist.sub("com.ericboehs.wrangle.voice2", "com.ericboehs.wrangle.voice2.test")
           .sub("Wrangle Voice", "Wrangle Voice Test")
    end

    def run!(*command)
      output, status = Open3.capture2e(*command)
      raise DriverError, "#{command.first} failed: #{output.lines.last(10).join}" unless status.success?
    end
  end

  # Which recognizer the app uses: Parakeet Ultra (downloaded once) or Apple's.
  module VoiceSpeech
    SPEECH = %w[parakeet apple].freeze

    def speech_options(parser, options)
      parser.on("--speech ENGINE", SPEECH, "parakeet (default; downloads ~630 MB once) or apple") do |v|
        options[:speech] = v
      end
      parser.on("--no-vocabulary", "Do not bias Parakeet towards app names and command words") do
        options[:plain] = true
      end
      parser.on("--no-speak", "Show agents' answers without reading them aloud") { options[:quiet] = true }
      parser.on("--keep DIR", "Save each recording (WAV) and what each recognizer heard") { |v| options[:keep] = v }
    end

    def agent_options(parser, options)
      parser.on("--agent", "Offer to ask pi when a request isn't understood") { options[:agent] = true }
      parser.on("--agent-direct", "Like --agent, but without asking first") do
        options[:agent] = options[:direct] = true
      end
      parser.on("--no-think-ahead", "Wait for final words before asking pi") { options[:wait] = "--no-think-ahead" }
      parser.on("--agent-model M", "Model for --agent") { |v| options[:model] = v }
    end

    def click_options(parser, options)
      parser.on("--no-early-open", "Wait for final words before opening an app or site") { options[:late] = true }
      parser.on("--careful-clicks", "Wait for hover and recheck before clicking") { options[:careful_clicks] = true }
      parser.on("--mouse", "Click with the mouse only, never by accessibility") { options[:mouse] = true }
    end

    def voice_switches(options)
      switches = []
      switches << "--no-speak" if options[:quiet]
      switches << "--no-echo-filter" if options[:no_echo]
      switches << "--careful-clicks" if options[:careful_clicks]
      switches << "--no-early-open" if options[:late]
      switches
    end

    # Ahead of the app's own arguments.
    def hearing(options, keep: false)
      args = ["--speech", options.fetch(:speech, "parakeet")]
      args << "--no-vocabulary" if options[:plain]
      args.push("--keep", File.expand_path(options[:keep])) if keep && options[:keep]
      args
    end
  end

  # Keep the app at a stable path with the same signature between launches for macOS privacy grants.
  module VoiceCommand
    include VoiceSigning # for objects that extend this module
    extend VoiceSigning # for VoiceCommand.run, which module_function does not give included methods
    include VoiceSpeech
    extend VoiceSpeech
    include VoiceBuilding
    extend VoiceBuilding

    EXE = File.expand_path("../../exe/wrangle", __dir__)

    module_function

    def run(argv)
      return LinuxVoiceCommand.run(argv) if linux?

      options = {}
      parser = OptionParser.new do |p|
        p.banner = "usage: wrangle voice [options] (macOS 26 or later)"
        p.on("--key CHORD", "Start or end a voice session (default ctrl+option+space)") { |v| options[:key] = v }
        input_options(p, options)
        agent_options(p, options)
        p.on("--no-echo-filter", "Do not capture Mac audio to remove speaker echo") { options[:no_echo] = true }
        click_options(p, options)
        p.on("--dry-run", "Show steps without sending anything") { options[:dry] = true }
        speech_options(p, options)
        p.on("--transcribe FILE", "Print the transcript only; no UI or actions") { |v| options[:file] = v }
        p.on("--build-only", "Build without launching") { options[:build] = true }
        p.on("-h", "--help") { return puts(p) || 0 }
      end
      parser.parse!(argv)
      start(argv, options, parser)
    rescue OptionParser::ParseError => e
      warn e.message
      2
    end

    def input_options(parser, options)
      parser.on("--heard TEXT", "With --dry-run or --test-build: act on TEXT as one sentence instead of " \
                                "the microphone") { |v| options[:heard] = v }
      parser.on("--test-build", "Build and start a separate app for tests, which takes --audio") do
        options[:test] = true
      end
      parser.on("--audio ITEM", "With --test-build: feed audio files instead of the microphone (repeat; also " \
                                "question, idle, working, pause:SECONDS to wait between them)") do |v|
        (options[:audio] ||= []) << audio_item(v)
      end
    end

    AUDIO_WAITS = /\A(question|idle|working|pause:\d+(\.\d+)?)\z/

    # A wait as it is, a file as its full path. Commas separate the items for the app.
    def audio_item(item)
      return item if item.match?(AUDIO_WAITS)
      raise OptionParser::InvalidArgument, "--audio #{item}" if item.include?(",")

      File.expand_path(item)
    end

    def problem(argv, options, parser)
      return parser unless argv.empty? && (!options[:model] || options[:agent])
      return "use --heard or --audio, not both" if options[:heard] && options[:audio]
      return "--key #{options[:key]}: #{SHORTCUT}" if options[:key] && !deliberate?(options[:key])
      if options[:heard] && !options[:test] && !options[:dry]
        return "--heard needs --dry-run or --test-build: any program could give the app words to act on"
      end

      "--audio needs --test-build: its files can say yes" if options[:audio] && !options[:test]
    end

    SHORTCUT = "use Control or Command with another modifier, such as ctrl+option+space, so that typing never " \
               "starts a session"
    MODIFIERS = { "ctrl" => :ctrl, "control" => :ctrl, "cmd" => :cmd, "command" => :cmd, "option" => :alt,
                  "alt" => :alt, "shift" => :shift }.freeze

    # The app checks the same (Launch.swift): any program can start it.
    def deliberate?(chord)
      held = chord.downcase.split("+")[..-2].filter_map { MODIFIERS[_1] }.uniq
      held.size > 1 && held.intersect?(%i[ctrl cmd])
    end

    def start(argv, options, parser)
      problem = problem(argv, options, parser)
      return warn(problem) || 2 if problem
      return warn("wrangle voice requires macOS 26 or later") || 5 unless mac?

      version = macos_version
      if version.split(".").first.to_i < 26
        return warn("wrangle voice requires macOS 26 or later; this Mac runs #{version}") || 5
      end

      app = options[:test] ? bundle(test: true) : bundle
      prepare unless options[:file] || options[:build]
      launch(app, options)
    end

    # The overlay that shows the pointer and keys starts now, in the background, not during the first request.
    def prepare = Pointer.autostart

    def mac? = RbConfig::CONFIG["host_os"].include?("darwin")
    def linux? = Platform.linux?

    # The app uses macOS 26's speech recognizer; an older Mac would only show compiler errors.
    def macos_version
      version, status = Open3.capture2("/usr/bin/sw_vers", "-productVersion")
      status.success? ? version.strip : "an unknown version"
    rescue SystemCallError
      "an unknown version"
    end

    def launch(app, options)
      return puts(app) || 0 if options[:build]
      return exec(File.join(app, BINARY), *hearing(options), "--transcribe", options[:file]) if options[:file]

      # Never what to run: that is sealed in the app (VoiceSealing), since any program can start it like this.
      args = [*hearing(options, keep: true), "--key", options.fetch(:key, "ctrl+option+space")]
      args.concat(voice_switches(options))
      # Said once more as an option: what a program started by `open` gets of the environment is macOS's affair.
      args << "--mouse" if options[:mouse] || ENV["WRANGLE_DIRECT_PRESS"] == "0"
      args.concat(options[:dry] ? ["--dry-run"] : agent(options))
      args.push("--heard", options[:heard]) if options[:heard]
      args.push("--audio", options[:audio].join(",")) if options[:audio]
      exec("/usr/bin/open", "-n", app, "--args", *args)
    end

    def agent(options)
      return [] unless options[:agent]

      ["--agent", options[:model].to_s, ("--agent-direct" if options[:direct]), options[:wait]].compact
    end
  end
end
