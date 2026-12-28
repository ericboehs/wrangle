import VNCCore
import XCTest

final class PictureWarmupTests: XCTestCase {
    func testOnlyShutdownWaitsForTheOneWarmup() {
        let pictures = DispatchGroup()
        let (release, gate) = AsyncStream<Void>.makeStream()
        var warmup = PictureWarmup()
        warmup.start(in: pictures) {
            for await _ in release {}
        }
        // The click has control while the warm-up cannot yet have finished.
        XCTAssertEqual(pictures.wait(timeout: .now()), .timedOut)
        warmup.start(in: pictures) { XCTFail("duplicate warm-up while busy") }
        gate.finish()
        XCTAssertEqual(pictures.wait(timeout: .now() + 2), .success)
        warmup.start(in: pictures) { XCTFail("duplicate warm-up after completion") }
        XCTAssertEqual(pictures.wait(timeout: .now() + 2), .success)
    }

    func testPictureDetailIsMillisecondsWithFixedLabels() {
        var trace = PressTrace()
        let start = ContinuousClock.now
        trace.picture(.windows, since: start, now: start)
        trace.picture(.filter, since: start, now: start + .microseconds(1650))
        trace.picture(.pointer, since: start, now: start + .milliseconds(3))
        trace.picture(.shot, since: start, now: start + .milliseconds(1045))
        trace.picture(.pixels, since: start, now: start + .milliseconds(4))
        trace.add("strip", 1054)
        XCTAssertEqual(trace.line(mouse: nil),
                       "way: press, window wait 0 ms, filter 2 ms, pointer 3 ms, first shot 1045 ms, pixels 4 ms, strip 1054 ms")
    }
}
