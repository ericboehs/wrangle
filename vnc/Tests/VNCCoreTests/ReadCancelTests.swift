import XCTest

@testable import VNCCore

final class ReadCancelTests: XCTestCase {
    func testAMessageThatHasBegunIsReadToItsEnd() async throws {
        let transport = ReplayTransport()
        let client = RFBClient(transport: transport)
        let reading = Task { try await client.readMessage() }
        transport.push(Data([3, 0, 0, 0, 0, 0])) // half the header of a cut text
        try await Task.sleep(nanoseconds: 30_000_000)
        reading.cancel()
        try await Task.sleep(nanoseconds: 30_000_000)
        transport.push(Data([0, 2]) + Data("hi".utf8) + Data([2]))
        guard case .serverCutText("hi") = try await reading.value else { return XCTFail("not the cut text") }
        guard case .bell = try await client.readMessage() else { return XCTFail("out of step") }
    }

    func testWaitingForAMessageIsCancelledAtOnce() async throws {
        let transport = ReplayTransport()
        let client = RFBClient(transport: transport)
        let reading = Task { try await client.readMessage() }
        try await Task.sleep(nanoseconds: 20_000_000)
        reading.cancel()
        do {
            _ = try await reading.value
            XCTFail("nothing was sent")
        } catch { XCTAssertTrue(error is CancellationError) }
        transport.push(Data([2]))
        guard case .bell = try await client.readMessage() else { return XCTFail("out of step") }
    }
}
