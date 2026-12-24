import Testing
@testable import VoiceCore

private func plan(_ batch: String, in app: String = "Notes", bundle: String = "") throws -> Plan {
    try Plan(request: "r", batch: batch, app: app, bundle: bundle)
}

private let paste = #"[{"action":"key","key":"super+v"}]"#
private let enter = #"[{"action":"key","key":"Return"}]"#

@Test func anOrdinaryPasteRunsAtOnce() throws {
    #expect(try !plan(paste).asks(secretClipboard: false, pasted: false))
}

@Test func aSecretClipboardOrATerminalAsksBeforeAPaste() throws {
    #expect(try plan(paste).asks(secretClipboard: true, pasted: false))
    #expect(try plan(paste, in: "Ghostty").asks(secretClipboard: false, pasted: false))
    #expect(try plan(paste, in: "iTerm2", bundle: "com.googlecode.iterm2").asks(secretClipboard: false, pasted: false))
    #expect(Risk.secret(["public.utf8-plain-text", "org.nspasteboard.ConcealedType"]))
    #expect(!Risk.secret(["public.utf8-plain-text"]))
}

@Test func returnAfterAPasteAsks() throws {
    let both = #"[{"action":"key","key":"super+v"},{"action":"key","key":"Return"}]"#
    #expect(try plan(both).asks(secretClipboard: false, pasted: false))
    #expect(try !plan(enter).asks(secretClipboard: false, pasted: false))
    #expect(try plan(enter).asks(secretClipboard: false, pasted: true))
    #expect(try plan(paste).leavesPaste(false))
    #expect(try plan(#"[{"action":"wheel","to":"down"}]"#).leavesPaste(true))
    #expect(try !plan(#"[{"action":"click","says":"Done"}]"#).leavesPaste(true))
}
