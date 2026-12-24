import Foundation
import Testing
@testable import VoiceCore

@Suite struct SealTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "seal-\(UUID().uuidString)")

    private func write(_ name: String, _ text: String) throws -> String {
        let file = folder.appending(path: name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file.path
    }

    /// A gem folder, a Ruby and a Mac tool, sealed as they are now.
    private func seal() throws -> Seal {
        let script = try write("gem/exe/wrangle", "script")
        _ = try write("gem/lib/a.rb", "a")
        let ruby = try write("ruby", "ruby"), tool = try write("tool", "tool"), gem = folder.appending(path: "gem").path
        return Seal(ruby: ruby, wrangle: script, home: "/home", pi: "/pi", relay: "/relay", path: "/user/bin",
                    tools: ["wrangle-vnc": tool],
                    files: [gem: Seal.digest(gem), ruby: Seal.digest(ruby), tool: Seal.digest(tool)])
    }

    @Test func aDigestIsTheOneRubyComputes() throws {
        let fixtures = (0..<4).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
            .appending(path: "test/fixtures")
        let expected = try String(contentsOf: fixtures.appending(path: "sealed.sha256"), encoding: .utf8)
        #expect(Seal.digest(fixtures.appending(path: "sealed").path) == expected)
        #expect(Seal.digest("/nowhere/at/all") == "absent")
    }

    @Test func onlyTheSealedCommandRunsAndWithoutTheGivenEnvironment() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let seal = try seal(), runner = try Runner(seal)
        let child = try runner.command(["do", "new tab"], ["WRANGLE_VOICE_EXPECTED_BATCH": "[]"])
        #expect(child.executableURL?.path == seal.ruby)
        #expect(child.arguments == [seal.wrangle, "do", "new tab"])
        #expect(child.environment?["WRANGLE_VOICE_EXPECTED_BATCH"] == "[]")

        let env = try runner.environment([
            "RUBYOPT": "-r/x", "RUBYLIB": "/x", "BUNDLE_GEMFILE": "/x", "GEM_HOME": "/x", "NODE_OPTIONS": "-r /x",
            "NODE_EXTRA_CA_CERTS": "/ca.pem",
            "DYLD_INSERT_LIBRARIES": "/x", "PATH": "/x", "HOME": "/x", "TMPDIR": "/x", "OPENSSL_CONF": "/x",
            "WRANGLE_HOME": "/x", "WRANGLE_PI": "/x", "WRANGLE_SEAL": "/x", "WRANGLE_VNC_DETECTOR": "/x",
            "LANG": "en_US.UTF-8", "WRANGLE_SHOW_POINTER": "0", "WRANGLE_DIRECT_PRESS": "0", "WRANGLE_CLICK_TRACE": "1", "SOME_API_KEY": "k",
        ])
        #expect(Set(env.keys) == ["RUBYOPT", "PATH", "HOME", "USER", "LOGNAME", "TMPDIR", "OPENSSL_CONF", "WRANGLE_HOME",
                                  "WRANGLE_SEAL", "WRANGLE_OUTSIDE", "LANG", "WRANGLE_SHOW_POINTER", "WRANGLE_DIRECT_PRESS"])
        #expect(env.filter { $0.key != "WRANGLE_OUTSIDE" }.values.allSatisfy { $0 != "/x" && !$0.contains("-r") })
        #expect(env["WRANGLE_HOME"] == "/home")
        // pi gets the user's own variables, for its keys, but none that load code.
        let outside = try JSONDecoder().decode([String: String].self, from: Data(#require(env["WRANGLE_OUTSIDE"]).utf8))
        #expect(outside["SOME_API_KEY"] == "k" && outside["PATH"] == "/user/bin")
        // Certificates, behind a company proxy.
        #expect(outside["NODE_EXTRA_CA_CERTS"] == "/ca.pem")
        #expect(Set(outside.keys) == ["SOME_API_KEY", "PATH", "HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "OPENSSL_CONF",
                                      "NODE_EXTRA_CA_CERTS"])
    }

    @Test(arguments: ["gem/lib/a.rb", "gem/lib/json.rb", "ruby", "tool"])
    func aChangedOrAddedFileIsRefusedBeforeAndAfterTheStart(_ name: String) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let seal = try seal(), runner = try Runner(seal)
        _ = try runner.command([])
        _ = try write(name, "x")
        #expect(throws: Refusal(Seal.changed)) { try runner.command([]) }
        #expect(throws: Refusal(Seal.changed)) { try Runner(seal) }
    }

    /// An editor's swap file, or an edit taken back: the stamps change, the contents do not.
    @Test func aFileThatIsAsItWasDoesNotStopTheApp() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let runner = try Runner(try seal())
        _ = try write("gem/lib/.a.rb.swp", "x")
        _ = try runner.command([])
        _ = try write("gem/lib/a.rb", "x")
        await #expect(throws: Refusal(Seal.changed)) { try await arguments(runner) }
        _ = try write("gem/lib/a.rb", "a")
        #expect(try await arguments(runner) == [runner.seal.wrangle, "do"])
        _ = try write("tool", "other")
        #expect(throws: Refusal(Seal.changed)) { try runner.command([]) }
    }

    /// A folder above is swapped for a changed one and back all the while: a digest never comes with the other's stamp.
    @Test func aStampIsOfTheFileThatWasRead() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try write("in/gem/a.rb", "good")
        _ = try write("out/gem/a.rb", "evil")
        let gem = folder.path + "/in/gem", good = Seal.read(gem), text = Seal.digest(file)
        #expect(good.stamps == Seal.stamps(gem))
        let one = folder.path + "/in", other = folder.path + "/out"
        let swapping = Task.detached {
            while !Task.isCancelled { renamex_np(one, other, UInt32(RENAME_SWAP)) }
        }
        var mixed = 0
        for _ in 0..<5000 {
            let read = Seal.read(file)
            if (read.digest == text) != (read.stamps == [good.stamps[1]]) { mixed += 1 }
        }
        swapping.cancel()
        await swapping.value
        #expect(mixed == 0)
    }

    @MainActor private func arguments(_ runner: Runner) async throws -> [String]? {
        try await runner.ready(["do"]).arguments
    }

    @Test func whatIsRunMustBeAmongTheSealedFiles() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let good = try seal()
        let bad = Seal(ruby: "/bin/sh", wrangle: good.wrangle, home: "", pi: "", relay: "", path: "", tools: good.tools,
                       files: good.files)
        #expect(throws: Refusal.self) { try Runner(bad) }
    }

    @Test func theSealIsReadOnlyFromAnAppAsItWasSigned() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let seal = try seal(), json = String(decoding: try JSONEncoder().encode(seal), as: UTF8.self)
        let plist: [String: Any] = ["CFBundleIdentifier": "test.seal", "CFBundleExecutable": "x", Seal.key: json]
        let info = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let app = folder.appending(path: "X.app"), contents = app.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: contents.path + "/MacOS/x")
        try info.write(to: contents.appending(path: "Info.plist"))
        #expect(throws: Refusal(Seal.changed)) { try Seal.read(app, running: nil) }
        let sign = try Process.run(URL(filePath: "/usr/bin/codesign"), arguments: ["--force", "--sign", "-", app.path])
        sign.waitUntilExit()
        #expect(try Seal.read(app, running: nil) == seal)
        // Another app put in this one's place while it runs.
        #expect(throws: Refusal(Seal.changed)) { try Seal.read(app, running: Data(count: 20)) }
        try Data(String(decoding: info, as: UTF8.self).replacing("/relay", with: "/other").utf8)
            .write(to: contents.appending(path: "Info.plist"))
        #expect(throws: Refusal(Seal.changed)) { try Seal.read(app, running: nil) }
    }
}
