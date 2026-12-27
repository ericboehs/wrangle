import Foundation
import Testing
@testable import VoiceCore

@Suite struct KeptTests {
    final class MemoryKey: KeptKey, @unchecked Sendable {
        var value: Data?
        var makesOnCreate: Bool
        init(_ value: Data?, makesOnCreate: Bool = false) {
            self.value = value
            self.makesOnCreate = makesOnCreate
        }
        func key(create: Bool) throws -> Data? {
            if value == nil, create, makesOnCreate { value = Data(repeating: 7, count: 32) }
            return value
        }
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "kept-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func routine(_ name: String) -> ReplayRoutine {
        ReplayRoutine(name: name, request: "Open GitHub billing",
                      steps: [ReplayStep(step: .object(["action": .string("open"), "url": .string("https://github.com")]),
                                         app: "Safari", bundle: "com.apple.Safari", site: "")],
                      end: ReplayEnd(app: "Safari", bundle: "com.apple.Safari", site: "github.com"))
    }

    @Test func savedStepsRoundTripAndAreReadableOnlyByTheUser() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "voice-kept.json")
        let key = MemoryKey(Data(repeating: 1, count: 32))
        let store = KeptStore(file: file, key: key)
        var kept = Kept()
        try kept.put(routine("go to billing"))
        try kept.put(ButtonName(words: "my avatar", label: "Open user navigation menu",
                                bundle: "com.apple.Safari", site: "github.com"))
        try store.save(kept)
        #expect(try store.load() == kept)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
    }

    @Test func aChangedByteIsRefusedAndNeverOverwritten() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "voice-kept.json")
        let key = MemoryKey(Data(repeating: 1, count: 32))
        let store = KeptStore(file: file, key: key)
        var kept = Kept()
        try kept.put(routine("go to billing"))
        try store.save(kept)
        var bytes = try Data(contentsOf: file)
        bytes[bytes.count - 1] ^= 0x01
        try bytes.write(to: file)
        #expect(throws: KeptError.changed) { try store.load() }
        var other = kept
        try other.put(routine("another"))
        #expect(throws: KeptError.changed) { try store.save(other) }
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func aMissingKeyIsRefusedAndNeverOverwritten() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "voice-kept.json")
        let writer = KeptStore(file: file, key: MemoryKey(Data(repeating: 1, count: 32)))
        var kept = Kept()
        try kept.put(routine("go to billing"))
        try writer.save(kept)
        let before = try Data(contentsOf: file)
        let missing = KeptStore(file: file, key: MemoryKey(nil))
        #expect(throws: KeptError.changed) { try missing.load() }
        var other = kept
        try other.put(routine("another"))
        #expect(throws: KeptError.changed) { try missing.save(other) }
        #expect(try Data(contentsOf: file) == before)
    }

    @Test func aWrongKeyIsRefusedAndNeverOverwritten() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "voice-kept.json")
        var kept = Kept()
        try kept.put(routine("go to billing"))
        try KeptStore(file: file, key: MemoryKey(Data(repeating: 1, count: 32))).save(kept)
        let before = try Data(contentsOf: file)
        let wrong = KeptStore(file: file, key: MemoryKey(Data(repeating: 2, count: 32)))
        #expect(throws: KeptError.changed) { try wrong.load() }
        #expect(throws: KeptError.changed) { try wrong.save(kept) }
        #expect(try Data(contentsOf: file) == before)
    }

    @Test func aTooLargeOrTruncatedFileIsRefusedAndNeverOverwritten() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "voice-kept.json")
        let store = KeptStore(file: file, key: MemoryKey(Data(repeating: 1, count: 32)))
        var kept = Kept()
        try kept.put(routine("go to billing"))
        try store.save(kept)
        let good = try Data(contentsOf: file)

        let tooLarge = Data(repeating: 0, count: KeptStore.maximumBytes + 1)
        try tooLarge.write(to: file)
        #expect(throws: KeptError.changed) { try store.load() }
        #expect(throws: KeptError.changed) { try store.save(kept) }
        #expect(try Data(contentsOf: file) == tooLarge)

        let truncated = good.prefix(good.count / 2)
        try Data(truncated).write(to: file)
        #expect(throws: KeptError.changed) { try store.load() }
        #expect(throws: KeptError.changed) { try store.save(kept) }
        #expect(try Data(contentsOf: file) == Data(truncated))
    }

    @Test func atMostOneHundredThingsAreKept() throws {
        var kept = Kept()
        for index in 0..<100 { try kept.put(routine("name number \(index)")) }
        #expect(throws: KeptError.tooMany) { try kept.put(routine("one too many")) }
        // Replacing an existing name still works at the limit.
        try kept.put(routine("name number 0"))
        #expect(kept.count == 100)
    }

    @Test func forgetEverythingMovesNothingWithoutTheYes() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "voice-kept.json")
        let store = KeptStore(file: file, key: MemoryKey(Data(repeating: 1, count: 32)))
        var kept = Kept()
        try kept.put(routine("go to billing"))
        try store.save(kept)
        let before = try Data(contentsOf: file)
        #expect(try store.forgetEverything(confirmed: false) == false)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try Data(contentsOf: file) == before)
        #expect(try store.load() == kept)
        #expect(try store.forgetEverything(confirmed: true) == true)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let old = dir.appending(path: "voice-kept.json.old")
        #expect(try Data(contentsOf: old) == before)
        #expect(try store.load() == Kept())
    }

    @Test func forgetEverythingWorksWhenTheFileIsRefused() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "voice-kept.json")
        let store = KeptStore(file: file, key: MemoryKey(Data(repeating: 1, count: 32)))
        let refused = Data("changed by someone else".utf8)
        try refused.write(to: file)
        #expect(throws: KeptError.changed) { try store.load() }
        #expect(try store.forgetEverything(confirmed: false) == false)
        #expect(try Data(contentsOf: file) == refused)
        #expect(try store.forgetEverything(confirmed: true) == true)
        #expect(try Data(contentsOf: dir.appending(path: "voice-kept.json.old")) == refused)
        #expect(try store.load() == Kept())
    }
}
