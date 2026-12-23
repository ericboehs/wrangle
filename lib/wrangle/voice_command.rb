# frozen_string_literal: true

require "digest"
require "open3"
require "optparse"
require "tmpdir"

module Wrangle
  # Signs the built app. macOS keeps the permissions it gave across rebuilds when a certificate signs it; an
  # ad-hoc signature ("-") is new on every build, so they would all have to be given again.
  module VoiceSigning
    def sign(app)
      identity = signing_identity
      run!("/usr/bin/codesign", "--force", "--sign", identity, app)
    rescue DriverError => e
      raise if identity == "-"

      warn "signing with #{identity} failed, so macOS will ask for permissions again: #{e.message}"
      run!("/usr/bin/codesign", "--force", "--sign", "-", app)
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
      parser.on("--agent-model M", "Model for --agent") { |v| options[:model] = v }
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

    ROOT = File.expand_path("../../voice", __dir__)
    EXE = File.expand_path("../../exe/wrangle", __dir__)
    BINARY = "Contents/MacOS/wrangle-voice"

    module_function

    def run(argv)
      options = {}
      parser = OptionParser.new do |p|
        p.banner = "usage: wrangle voice [options] (macOS 26 or later)"
        p.on("--key CHORD", "Start or end a voice session (default ctrl+option+space)") { |v| options[:key] = v }
        p.on("--heard TEXT", "Act on TEXT as one sentence instead of the microphone") { |v| options[:heard] = v }
        p.on("--audio ITEM", "Feed audio files instead of the microphone (repeat; also question, idle, working, " \
                             "pause:SECONDS to wait between them)") { |v| (options[:audio] ||= []) << audio_item(v) }
        agent_options(p, options)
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

    AUDIO_WAITS = /\A(question|idle|working|pause:\d+(\.\d+)?)\z/

    # A wait as it is, a file as its full path. Commas separate the items for the app.
    def audio_item(item)
      return item if item.match?(AUDIO_WAITS)
      raise OptionParser::InvalidArgument, "--audio #{item}" if item.include?(",")

      File.expand_path(item)
    end

    def start(argv, options, parser)
      return warn(parser) || 2 unless argv.empty? && (!options[:model] || options[:agent])
      return warn("use --heard or --audio, not both") || 2 if options[:heard] && options[:audio]
      return warn("wrangle voice requires macOS 26 or later") || 5 unless mac?

      version = macos_version
      if version.split(".").first.to_i < 26
        return warn("wrangle voice requires macOS 26 or later; this Mac runs #{version}") || 5
      end

      launch(bundle, options)
    end

    def relay = AgentLink.locate.to_s
    def mac? = RbConfig::CONFIG["host_os"].include?("darwin")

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

      args = [*hearing(options, keep: true), *agents(options), "--ruby", RbConfig.ruby, "--wrangle", EXE,
              "--key", options.fetch(:key, "ctrl+option+space")]
      args << "--dry-run" if options[:dry]
      if options[:agent] && !options[:dry]
        args.push("--agent", AgentCommand.binary, ENV.fetch("PATH"), options[:model].to_s)
        args << "--agent-direct" if options[:direct]
      end
      args.push("--heard", options[:heard]) if options[:heard]
      args.push("--audio", options[:audio].join(",")) if options[:audio]
      exec("/usr/bin/open", "-n", app, "--args", *args)
    end

    # The relay to the user's agent sessions (found now, with the shell's PATH) and that PATH, for node.
    def agents(options)
      ["--agents", relay, ENV.fetch("PATH", ""), *("--no-speak" if options[:quiet])]
    end

    def bundle(dir = File.expand_path("../voice", SwiftTool.cache_dir))
      app = File.join(dir, "Wrangle Voice.app")
      stamp = File.join(dir, "digest")
      FileUtils.mkdir_p(dir)
      File.open(File.join(dir, "build.lock"), "w") do |lock|
        lock.flock(File::LOCK_EX)
        key = source_key
        return app if File.executable?(File.join(app, BINARY)) && File.file?(stamp) && File.read(stamp) == key

        build(dir, app)
        File.write(stamp, key)
      end
      app
    end

    def source_key
      digest = Digest::SHA256.new
      sources = "{*.icns,*.png,Info.plist,Package.swift,Package.resolved,Sources/**/*.swift}"
      Dir.glob(sources, base: ROOT).sort.each do |file|
        digest << file << "\0" << File.binread(File.join(ROOT, file)) << "\0"
      end
      digest.hexdigest
    end

    def build(dir, app)
      scratch = File.join(dir, ".build")
      run!(SwiftTool::SWIFT, "build", "-c", "release", "--package-path", ROOT, "--scratch-path", scratch)
      Dir.mktmpdir("stage", dir) do |stage|
        staged = File.join(stage, File.basename(app))
        FileUtils.mkdir_p(File.dirname(File.join(staged, BINARY)))
        FileUtils.cp(File.join(scratch, "release/wrangle-voice"), File.join(staged, BINARY))
        FileUtils.cp(File.join(ROOT, "Info.plist"), File.join(staged, "Contents"))
        resources = FileUtils.mkdir_p(File.join(staged, "Contents/Resources")).first
        FileUtils.cp(Dir.glob(File.join(ROOT, "*.{icns,png}")), resources)
        sign(staged)
        FileUtils.rm_rf(app)
        File.rename(staged, app)
      end
    end

    def run!(*command)
      output, status = Open3.capture2e(*command)
      raise DriverError, "#{command.first} failed: #{output.lines.last(10).join}" unless status.success?
    end
  end
end
