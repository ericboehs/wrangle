import Testing
import VoiceCore

struct PreparedPlanTests {
    @Test func onlyOneRiskyClickCanWaitForTheLocalAnswer() throws {
        func eligible(_ batch: String, site: String? = nil, said: String? = nil) throws -> Bool {
            try Plan(request: "click Install", batch: batch, app: "Sample", said: said, requireSite: site).preparesClick
        }
        let click = #"[{"action":"click","says":"Install"}]"#
        #expect(try eligible(click))
        #expect(try !eligible(click, site: "example.com"))
        #expect(try !eligible(click, said: "do that again"))
        #expect(try !eligible(#"[{"action":"click","says":"Details"}]"#))
        #expect(try !eligible(#"[{"action":"click","says":"Install","number":2}]"#))
        #expect(try !eligible(#"[{"action":"click","says":"Install","button":"right"}]"#))
        #expect(try !eligible(#"[{"action":"click","says":"Install"},{"action":"key","key":"Return"}]"#))
    }
}
