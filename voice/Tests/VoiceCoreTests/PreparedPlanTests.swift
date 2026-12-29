import Testing
import VoiceCore

struct PreparedPlanTests {
    @Test func previewMustSucceedAndMatchByteForByte() throws {
        let batch = #"[{"action":"click","says":"Install"}]"#
        let plan = try Plan(request: "click Install", batch: batch, app: "Sample")
        #expect(plan.checkedPreview(batch, status: 0))
        #expect(!plan.checkedPreview(batch, status: 1))
        #expect(!plan.checkedPreview(batch + " ", status: 0))
    }

    @Test func onlyAnExactPrePressRefusalCanRetry() {
        let changed = "what is under the pointer changed; nothing was clicked"
        #expect(Plan.retryPrepared(changed, status: 5))
        #expect(!Plan.retryPrepared(changed, status: 8))
        #expect(!Plan.retryPrepared("clicked once, then stopped: " + changed, status: 5))
        #expect(!Plan.retryPrepared("you moved the mouse; nothing was clicked", status: 5))
    }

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
