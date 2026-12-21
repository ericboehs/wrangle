# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "optparse"
require "time"

module Wrangle
  # Safe, stdlib-only lifecycle management for disposable Tart acceptance VMs.
  module TartAcceptance
    REPORT_SCHEMA = "wrangle.tart-lifecycle.v1"
    DEFAULT_IMAGE = "ghcr.io/cirruslabs/macos-tahoe-base:latest"
    DEFAULT_BASE = "wrangle-tahoe-base"
    ORIGINAL_PROVISIONED = "wrangle-provisioned-base"
    DEFAULT_PROVISIONED = "wrangle-provisioned-base-v2"
    PI_PROVISIONED = "wrangle-pi-base"
    PROTECTED_BASES = [DEFAULT_BASE, ORIGINAL_PROVISIONED, DEFAULT_PROVISIONED, PI_PROVISIONED].freeze
    DEFAULT_VM = "wrangle-acceptance"
    UP_DEFAULT_VM = "wrangle-bench"
    REPO_ROOT = File.expand_path("../..", __dir__)
    SHARED_LIB_PATH = "/Volumes/My Shared Files/wrangle/lib"
    DEFAULT_LOG_ROOT = File.expand_path("~/.wrangle/tart")
    NAME = /\A[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}\z/
    PREFLIGHT_CONFIRMATIONS = 3
    PREFLIGHT_SCRIPT = <<~'SHELL'
      state="$HOME/Library/Group Containers/group.com.apple.loginwindow.persistent-apps/persistantApps"
      running=false
      persisted=false
      /usr/bin/pgrep -x "Setup Assistant" >/dev/null && running=true
      if test -f "$state" && /usr/bin/grep -aFq com.apple.setupassistant "$state"; then
        persisted=true
      fi
      printf '{"setup_assistant_running":%s,"setup_assistant_persisted":%s}\n' "$running" "$persisted"
    SHELL

    class LifecycleError < StandardError; end

    class Shell
      Result = Data.define(:stdout, :stderr, :success)

      def call(*argv)
        stdout, stderr, status = Open3.capture3(*argv)
        Result.new(stdout:, stderr:, success: status.success?)
      rescue Errno::ENOENT
        Result.new(stdout: "", stderr: "missing executable", success: false)
      end

      def spawn(*argv, log:)
        FileUtils.mkdir_p(File.dirname(log), mode: 0o700)
        File.open(log, File::WRONLY | File::CREAT | File::APPEND, 0o600) do |file|
          Process.spawn(*argv, out: file, err: file, pgroup: true)
        end
      end

      def alive?(pid)
        Process.kill(0, pid)
        true
      rescue Errno::ESRCH
        false
      end
    end

    class Manager
      def initialize(shell: Shell.new, tart: ENV.fetch("TART_BIN", "tart"), log_root: DEFAULT_LOG_ROOT,
                     sleeper: Kernel.method(:sleep), monotonic: nil, wall_clock: nil)
        @shell = shell
        @tart = tart
        @log_root = log_root
        @sleeper = sleeper
        @monotonic = monotonic || -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
        @wall_clock = wall_clock || -> { Time.now.utc }
      end

      def status(name: DEFAULT_VM)
        validate_name!(name)
        vm = find(name)
        report("status", vm ? safe_vm(vm) : { "name" => name, "state" => "absent", "running" => false })
      end

      def bootstrap(source: DEFAULT_IMAGE, name: DEFAULT_BASE, cpu: 8, memory: 16_384,
                    display: "1440x900")
        validate_name!(name)
        raise LifecycleError, "Tart image source is required" if source.to_s.empty?
        raise LifecycleError, "VM #{name.inspect} already exists" if find(name)

        cpu = positive_integer(cpu, "CPU")
        memory = positive_integer(memory, "memory")
        raise LifecycleError, "Display size is required" if display.to_s.empty?

        clone_with_settings(source, name, "--cpu", cpu.to_s, "--memory", memory.to_s,
                            "--display", display.to_s, "--display-refit")
        report("bootstrap", safe_vm(find!(name)))
      end

      def clone(source: DEFAULT_PROVISIONED, name: DEFAULT_VM)
        validate_name!(source)
        validate_name!(name)
        raise LifecycleError, "Source VM #{source.inspect} is not available" unless find(source)
        raise LifecycleError, "VM #{name.inspect} already exists" if find(name)

        clone_with_settings(source, name, "--random-mac", "--random-serial")
        report("clone", safe_vm(find!(name)).merge("source_vm" => source))
      end

      def preflight(name: DEFAULT_VM, timeout: 60)
        validate_name!(name)
        vm = find!(name)
        raise LifecycleError, "Start #{name.inspect} before running its guest preflight" unless vm["Running"] == true

        checks = wait_for_clean_preflight(name, timeout:)
        report("preflight", safe_vm(find!(name)).merge("preflight" => checks))
      end

      def snapshot(source: DEFAULT_VM, target: DEFAULT_PROVISIONED, timeout: 60)
        validate_name!(source)
        validate_name!(target)
        source_vm = find!(source)
        unless source_vm["Running"] == true
          raise LifecycleError, "Start #{source.inspect} before preserving it so its guest preflight can run"
        end
        raise LifecycleError, "VM #{target.inspect} already exists" if find(target)

        checks = wait_for_clean_preflight(source, timeout:)
        stop(name: source, timeout:)
        clone_with_settings(source, target, "--random-mac", "--random-serial")
        report("snapshot", safe_vm(find!(target)).merge("source_vm" => source,
                                                        "source_preflight" => checks))
      end

      def start(name: DEFAULT_VM, headless: false, timeout: 60)
        validate_name!(name)
        vm = find!(name)
        if vm["Running"] == true
          checks = wait_for_clean_preflight(name, timeout:)
          return report("start", safe_vm(vm).merge("changed" => false, "preflight" => checks))
        end

        log = File.join(@log_root, "#{name}.log")
        argv = [@tart, "run"]
        argv << "--no-graphics" if headless
        argv << name
        pid = begin
          @shell.spawn(*argv, log:)
        rescue SystemCallError
          raise LifecycleError, "Could not start Tart"
        end
        wait_for(name, timeout:, desired: true, pid:)
        checks = begin
          wait_for_clean_preflight(name, timeout:)
        rescue LifecycleError
          stop_after_failed_start(name, timeout:)
          raise
        end
        report("start", safe_vm(find!(name)).merge("changed" => true, "headless" => headless,
                                                   "log" => log, "preflight" => checks))
      end

      # Boots a VM headless with the repo shared at /Volumes/My Shared Files/wrangle and waits
      # until the guest answers exec, a user is logged in at the console and the share is visible.
      # Never clones, resets or deletes a VM.
      def up(name: UP_DEFAULT_VM, dir: REPO_ROOT, timeout: 180)
        validate_name!(name)
        seconds = positive_integer(timeout, "timeout")
        shared_dir = File.expand_path(dir.to_s)
        raise LifecycleError, "Shared directory is required" if dir.to_s.empty?
        raise LifecycleError, "Shared directory #{shared_dir} does not exist" unless File.directory?(shared_dir)

        vm = find!(name)
        changed = false
        if vm["Running"] == true
          unless shared_folder_present?(name)
            stop(name:, timeout: seconds)
            boot_with_share(name, shared_dir, timeout: seconds)
            changed = true
          end
        else
          boot_with_share(name, shared_dir, timeout: seconds)
          changed = true
        end

        checks = wait_for_guest_ready(name, timeout: seconds)
        report("up", safe_vm(find!(name)).merge(
                       "changed" => changed, "headless" => true, "dir" => shared_dir,
                       "shared_folder" => "/Volumes/My Shared Files/wrangle", "ip" => guest_ip(name),
                       "log" => File.join(@log_root, "#{name}.log"), "guest" => checks
                     ))
      end

      def stop(name: DEFAULT_VM, timeout: 60)
        validate_name!(name)
        vm = find!(name)
        return report("stop", safe_vm(vm).merge("changed" => false)) unless vm["Running"] == true

        seconds = positive_integer(timeout, "timeout")
        run!("stop", name, "--timeout", seconds.to_s)
        wait_for(name, timeout: seconds + 5, desired: false)
        report("stop", safe_vm(find!(name)).merge("changed" => true))
      end

      def reset(source: DEFAULT_PROVISIONED, name: DEFAULT_VM, replace: false, timeout: 60)
        validate_name!(source)
        validate_name!(name)
        raise LifecycleError, "Reset requires --replace" unless replace
        raise LifecycleError, "Refusing to replace a protected base VM" if
          (PROTECTED_BASES + [source]).include?(name)
        raise LifecycleError, "Source VM #{source.inspect} is not available" unless find(source)

        stop(name:, timeout:) if find(name)&.fetch("Running", false)
        run!("delete", name) if find(name)
        clone(source:, name:).merge("command" => "reset")
      end

      private

      def inventory
        result = @shell.call(@tart, "list", "--format", "json")
        raise LifecycleError, "Could not list Tart VMs" unless result.success

        parsed = JSON.parse(result.stdout)
        raise LifecycleError, "Tart returned an invalid inventory" unless parsed.is_a?(Array)

        parsed
      rescue JSON::ParserError
        raise LifecycleError, "Tart returned invalid JSON"
      end

      def find(name) = inventory.find { |vm| vm["Name"] == name }

      def find!(name)
        find(name) || raise(LifecycleError, "VM #{name.inspect} is not available")
      end

      def run!(*arguments)
        result = @shell.call(@tart, *arguments)
        return result.stdout if result.success

        raise LifecycleError, "Tart #{arguments.first} failed"
      end

      def clone_with_settings(source, name, *settings)
        created = false
        run!("clone", source, name)
        created = true
        run!("set", name, *settings)
      rescue LifecycleError => e
        if created
          cleanup = @shell.call(@tart, "delete", name)
          raise LifecycleError, "Tart clone cleanup failed" unless cleanup.success
        end
        raise e
      end

      def wait_for(name, timeout:, desired:, pid: nil)
        deadline = @monotonic.call + positive_integer(timeout, "timeout")
        loop do
          vm = find(name)
          return if vm && vm["Running"] == desired
          raise LifecycleError, "Tart run exited before #{name.inspect} started" if pid && !@shell.alive?(pid)
          raise LifecycleError, "Timed out waiting for #{name.inspect}" if @monotonic.call >= deadline

          @sleeper.call(0.25)
        end
      end

      def wait_for_clean_preflight(name, timeout:)
        deadline = @monotonic.call + positive_integer(timeout, "timeout")
        confirmations = 0
        loop do
          vm = find(name)
          unless vm && vm["Running"] == true
            raise LifecycleError, "VM #{name.inspect} stopped before its guest preflight completed"
          end

          checks = guest_preflight(name)
          if checks
            enforce_clean_preflight!(name, checks)
            confirmations += 1
            return checks.merge("safe" => true) if confirmations >= PREFLIGHT_CONFIRMATIONS
          else
            confirmations = 0
          end
          raise LifecycleError, "Timed out waiting for #{name.inspect} guest preflight" if @monotonic.call >= deadline

          @sleeper.call(1)
        end
      end

      def guest_preflight(name)
        result = @shell.call(@tart, "exec", name, "/bin/zsh", "-lc", PREFLIGHT_SCRIPT)
        return unless result.success

        parsed = JSON.parse(result.stdout)
        keys = %w[setup_assistant_persisted setup_assistant_running]
        valid = parsed.is_a?(Hash) && parsed.keys.sort == keys &&
                keys.all? { |key| [true, false].include?(parsed[key]) }
        raise LifecycleError, "Tart guest preflight returned invalid output" unless valid

        parsed
      rescue JSON::ParserError
        raise LifecycleError, "Tart guest preflight returned invalid output"
      end

      def enforce_clean_preflight!(name, checks)
        if checks["setup_assistant_running"]
          raise LifecycleError, "VM #{name.inspect} preflight refused: Setup Assistant is running"
        end
        return unless checks["setup_assistant_persisted"]

        raise LifecycleError,
              "VM #{name.inspect} preflight refused: Setup Assistant is persisted for login restoration"
      end

      def shared_folder_present?(name)
        @shell.call(@tart, "exec", name, "/bin/ls", SHARED_LIB_PATH).success
      end

      def boot_with_share(name, shared_dir, timeout:)
        log = File.join(@log_root, "#{name}.log")
        argv = [@tart, "run", name, "--no-graphics", "--dir=wrangle:#{shared_dir}"]
        pid = begin
          @shell.spawn(*argv, log:)
        rescue SystemCallError
          raise LifecycleError, "Could not start Tart"
        end
        wait_for(name, timeout:, desired: true, pid:)
      end

      def wait_for_guest_ready(name, timeout:)
        deadline = @monotonic.call + timeout
        loop do
          vm = find(name)
          unless vm && vm["Running"] == true
            raise LifecycleError, "VM #{name.inspect} stopped while waiting for its guest"
          end

          who = @shell.call(@tart, "exec", name, "/usr/bin/who")
          share = @shell.call(@tart, "exec", name, "/bin/ls", SHARED_LIB_PATH)
          if who.success && who.stdout.include?("console") && share.success
            return { "exec" => true, "console_user" => true, "shared_folder" => true }
          end
          raise LifecycleError, "Timed out waiting for #{name.inspect} guest" if @monotonic.call >= deadline

          @sleeper.call(1)
        end
      end

      def guest_ip(name)
        result = @shell.call(@tart, "ip", name)
        raise LifecycleError, "Tart ip failed" unless result.success

        ip = result.stdout.lines.first.to_s.strip
        raise LifecycleError, "Tart ip returned no address" if ip.empty?

        ip
      end

      def stop_after_failed_start(name, timeout:)
        stop(name:, timeout:)
      rescue LifecycleError
        raise LifecycleError, "VM #{name.inspect} failed guest preflight and could not be stopped"
      end

      def validate_name!(name)
        raise LifecycleError, "Invalid Tart VM name" unless name.is_a?(String) && name.match?(NAME)
      end

      def positive_integer(value, label)
        parsed = Integer(value)
        raise LifecycleError, "#{label} must be positive" unless parsed.positive?

        parsed
      rescue ArgumentError, TypeError
        raise LifecycleError, "#{label} must be positive"
      end

      def safe_vm(record)
        {
          "name" => record["Name"].to_s,
          "state" => record["State"].to_s,
          "running" => record["Running"] == true,
          "source" => record["Source"].to_s,
          "disk_gb" => record["Disk"].to_i,
          "size_gb" => record["Size"].to_i
        }
      end

      def report(command, vm_record)
        { "schema" => REPORT_SCHEMA, "at" => @wall_clock.call.iso8601, "command" => command, "vm" => vm_record }
      end
    end

    class CLI
      def self.run(argv, out: $stdout, err: $stderr, manager: Manager.new)
        command = argv.shift unless %w[-h --help].include?(argv.first)
        options = parse(argv, out)
        return 0 if options == :help
        raise LifecycleError, "Choose a lifecycle command" if command.to_s.empty?
        raise LifecycleError, "Unexpected arguments: #{argv.join(" ")}" unless argv.empty?

        report = dispatch(manager, command, options)
        out.puts JSON.pretty_generate(report)
        0
      rescue LifecycleError, OptionParser::ParseError => e
        err.puts "Tart acceptance: #{e.message}"
        2
      rescue Interrupt
        err.puts "Tart acceptance: interrupted"
        130
      end

      # OptionParser necessarily writes every supported option into a shared result hash.
      # rubocop:disable Metrics/AbcSize, Metrics/MethodLength
      def self.parse(argv, out)
        options = {
          name: DEFAULT_VM, name_given: false, source: nil, target: DEFAULT_PROVISIONED,
          timeout: 60, cpu: 8, memory: 16_384, display: "1440x900", headless: false, replace: false,
          dir: nil
        }
        parser = OptionParser.new do |opts|
          opts.banner = "Usage: tart_vm COMMAND [options]"
          opts.separator "Commands: status, bootstrap, clone, preflight, snapshot, start, stop, reset, up"
          opts.separator "Default provisioned source: #{DEFAULT_PROVISIONED}"
          opts.on("--name NAME", "working VM name") do |value|
            options[:name] = value
            options[:name_given] = true
          end
          opts.on("--dir PATH", "host repo directory shared as wrangle for up (default: this checkout)") do |value|
            options[:dir] = value
          end
          opts.on("--source NAME", "source VM or OCI image") { |value| options[:source] = value }
          opts.on("--target NAME", "snapshot target VM") { |value| options[:target] = value }
          opts.on("--timeout SECONDS", Integer) { |value| options[:timeout] = value }
          opts.on("--cpu COUNT", Integer) { |value| options[:cpu] = value }
          opts.on("--memory MIB", Integer) { |value| options[:memory] = value }
          opts.on("--display SIZE") { |value| options[:display] = value }
          opts.on("--headless", "start without a GUI") { options[:headless] = true }
          opts.on("--replace", "explicitly authorize replacement for reset") { options[:replace] = true }
          opts.on("-h", "--help") do
            out.puts opts
            return :help
          end
        end
        parser.parse!(argv)
        options
      end
      private_class_method :parse
      # rubocop:enable Metrics/AbcSize, Metrics/MethodLength

      # Dispatch keeps CLI defaults and keyword mapping visible in one bounded place.
      # rubocop:disable Metrics/AbcSize, Metrics/CyclomaticComplexity
      def self.dispatch(manager, command, options)
        case command
        when "status" then manager.status(name: options[:name])
        when "bootstrap"
          manager.bootstrap(source: options[:source] || DEFAULT_IMAGE,
                            name: options[:name] == DEFAULT_VM ? DEFAULT_BASE : options[:name],
                            cpu: options[:cpu], memory: options[:memory], display: options[:display])
        when "clone" then manager.clone(source: options[:source] || DEFAULT_PROVISIONED, name: options[:name])
        when "preflight" then manager.preflight(name: options[:name], timeout: options[:timeout])
        when "snapshot"
          manager.snapshot(source: options[:name], target: options[:target], timeout: options[:timeout])
        when "start" then manager.start(name: options[:name], headless: options[:headless], timeout: options[:timeout])
        when "up"
          manager.up(name: options[:name_given] ? options[:name] : UP_DEFAULT_VM,
                     dir: options[:dir] || REPO_ROOT, timeout: options[:timeout])
        when "stop" then manager.stop(name: options[:name], timeout: options[:timeout])
        when "reset"
          manager.reset(source: options[:source] || DEFAULT_PROVISIONED, name: options[:name],
                        replace: options[:replace],
                        timeout: options[:timeout])
        else raise LifecycleError, "Unknown lifecycle command #{command.inspect}"
        end
      end
      private_class_method :dispatch
      # rubocop:enable Metrics/AbcSize, Metrics/CyclomaticComplexity
    end
  end
end
