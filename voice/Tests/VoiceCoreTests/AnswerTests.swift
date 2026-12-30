import Testing
import VoiceCore

@Test func onlyStandaloneCommandsInterruptAnswers() throws {
    func interrupts(_ words: String, _ batch: String) throws -> Bool {
        try Plan(request: words, batch: batch, app: "Writer").interruptsAnswer(sites: ["atlas": ["atlas.example"]])
    }
    let opening = #"[{"action":"open","app":"Atlas"}]"#
    for words in ["Open Atlas", "Switch to Atlas", "Focus Atlas"] {
        #expect(try interrupts(words, opening))
    }
    for words in ["Atlas", "the first one", "yes", "open the first one", "open Atlas then tell me more"] {
        #expect(try !interrupts(words, opening))
    }
    #expect(try interrupts("Open Atlas", #"[{"action":"open","url":"https://atlas.example/"}]"#))
    #expect(try !interrupts("Open Atlas", #"[{"action":"open","url":"https://unknown.example/"}]"#))
    #expect(try interrupts("Click blue", #"[{"action":"click","says":"blue"}]"#))
    #expect(try interrupts("Scroll down", #"[{"action":"wheel","to":"down"}]"#))
    #expect(try interrupts("Press tab", #"[{"action":"key","key":"Tab"}]"#))
    #expect(try interrupts("Play", #"[{"action":"play"}]"#))
    for words in ["Click it", "click on that", "Please click this", "double click them", "Click those"] {
        #expect(try !interrupts(words, #"[{"action":"click","says":"it"}]"#), "\(words)")
    }
    #expect(try !interrupts("Play it", #"[{"action":"play"}]"#))
    #expect(try !interrupts("Pause that", #"[{"action":"pause"}]"#))
    for words in ["open both", "Open it", "go to that", "switch to this"] { #expect(try !interrupts(words, opening), "\(words)") }
    #expect(try interrupts("Click Items", #"[{"action":"click","says":"Items"}]"#))
    #expect(try interrupts("Open Thatcher", #"[{"action":"open","app":"Thatcher"}]"#))
}
