import AppKit
import VoiceCore

enum ModelChoice: Equatable {
    case automatic, pick(String)

    func arguments(default model: String) -> [String] {
        switch self {
        case .automatic: ["--menu"] + (model.isEmpty ? [] : ["--model", model])
        case let .pick(id): ["--pick", id]
        }
    }
}

struct ModelList: Decodable {
    struct Entry: Decodable { let model, name: String }
    var choices: [Entry] = []
    var rules = false

    static func current(_ runner: Runner) throws -> Self {
        FileManager.default.fileExists(atPath: runner.seal.home + "/voice.json") ? try read(runner) : Self()
    }

    // Use the broker's validated snapshot, not a second, more permissive voice.json parser.
    static func read(_ runner: Runner) throws -> Self {
        let child = try runner.command(["agent", "--session", "--choices"])
        let pipe = Pipe()
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = pipe
        child.standardError = FileHandle.nullDevice
        try child.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        guard child.terminationStatus == 0, let list = try? JSONDecoder().decode(Self.self, from: data) else {
            struct Failure: Decodable { let text: String }
            throw Refusal((try? JSONDecoder().decode(Failure.self, from: data))?.text ?? "Cannot read voice.json.")
        }
        return list
    }

    func name(_ choice: ModelChoice) -> String {
        choices.first { .pick($0.model) == choice }?.name ?? "Automatic"
    }

    func possibleCommand(_ text: String) -> Bool {
        let words = Heard.words(text)
        return "use the automatic model".hasPrefix(words) || choices.contains {
            let name = Heard.words($0.name)
            return "use \(name)".hasPrefix(words) || "switch to \(name) model".hasPrefix(words)
        }
    }

    func command(_ text: String) -> ModelChoice? {
        // A name may be heard as one word or two.
        func joined(_ words: String) -> String { Heard.words(words).replacing(" ", with: "") }
        let words = Heard.words(text)
        if words == "use the automatic model" || words == "use automatic" { return .automatic }
        guard let said = words.wholeMatch(of: /(?:use|switch to) (.+?)(?: model)?/) else { return nil }
        let name = joined(String(said.1))
        let matches = choices.filter { joined($0.name) == name || joined($0.name) == name + "model" }
        return matches.count == 1 ? .pick(matches[0].model) : nil
    }
}

/// Never follow a link, read a pipe or expose the choice through a world-readable temporary file.
struct ModelStore {
    let home: String
    var path: String { home + "/voice-model" }
    private let invalid = Refusal("Saved model unavailable. Back to Automatic.")

    func load(_ list: ModelList) throws -> ModelChoice {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0, errno == ENOENT { return .automatic }
        guard fd >= 0 else { throw invalid }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_mode & 0o7777 == 0o600, info.st_size <= 32_768,
              let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: 32_769),
              let entry = list.choices.first(where: { data.elementsEqual($0.model.utf8) }) else { throw invalid }
        return .pick(entry.model)
    }

    func save(_ choice: ModelChoice) throws {
        let error = Refusal("Couldn’t save the AI choice.")
        guard case let .pick(model) = choice else {
            guard unlink(path) == 0 || errno == ENOENT else { throw error }
            return
        }
        let temporary = path + "." + UUID().uuidString
        let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw error }
        defer { close(fd); unlink(temporary) }
        try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: Data(model.utf8))
        guard rename(temporary, path) == 0 else { throw error }
    }
}

@MainActor final class ModelPicker: NSObject {
    let menu = NSMenu(title: "AI")
    var picked: (ModelChoice) -> Void = { _ in }
    private(set) var list = ModelList()
    private(set) var choice = ModelChoice.automatic
    private var items: [ModelChoice] = []

    func update(_ list: ModelList, choice: ModelChoice) {
        self.list = list
        self.choice = choice
        menu.removeAllItems()
        items = [.automatic] + list.choices.map { .pick($0.model) }
        for (index, option) in items.enumerated() {
            let item = menu.addItem(withTitle: list.name(option), action: #selector(selectModel), keyEquivalent: "")
            item.tag = index
            item.target = self
            item.state = choice == option ? .on : .off
        }
        if list.rules {
            menu.addItem(.separator())
            menu.addItem(withTitle: "Rules in voice.json take priority", action: nil, keyEquivalent: "").isEnabled = false
        }
    }

    @objc private func selectModel(_ item: NSMenuItem) {
        guard item.menu === menu, items.indices.contains(item.tag), let event = NSApp.currentEvent,
              [.leftMouseUp, .leftMouseDown, .keyDown].contains(event.type), let cg = event.cgEvent,
              !InputWatch.ours(pid_t(truncatingIfNeeded: cg.getIntegerValueField(.eventSourceUnixProcessID))) else { return }
        picked(items[item.tag])
    }
}
