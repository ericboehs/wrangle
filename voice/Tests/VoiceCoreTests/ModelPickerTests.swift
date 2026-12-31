import Foundation
import Testing
@testable import wrangle_voice

@Test func exactSpokenPicksOnly() {
    let models = ModelList(choices: [.init(model: "demo/one", name: "Blue Jay"), .init(model: "demo/two", name: "Dawn")], rules: true)
    for text in ["use Blue Jay", "Switch to BLUE JAY.", "switch to Blue Jay model"] {
        #expect(models.command(text) == .pick("demo/one"))
    }
    #expect(models.command("use the automatic model") == .automatic)
    for text in ["use my phone", "switch to a blue jay", "use Blue Jay now", "read use Dawn", "use demo/one", "use Blue"] {
        #expect(models.command(text) == nil)
    }
}

@Test func storedPickMustStillBeListed() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: home) }
    let store = ModelStore(home: home.path)
    let models = ModelList(choices: [.init(model: "demo/one", name: "Blue Jay")], rules: false)
    try store.save(.pick("demo/one"))
    #expect(try store.load(models) == .pick("demo/one"))
    let attrs = try FileManager.default.attributesOfItem(atPath: store.path)
    #expect(attrs[.posixPermissions] as? Int == 0o600)
    #expect(throws: (any Error).self) { try store.load(ModelList()) }
    try store.save(.automatic)
    #expect(try store.load(models) == .automatic)
}
