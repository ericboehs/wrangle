import Foundation
import XCTest

@testable import VNCCore

final class VNCSessionTests: XCTestCase {
    func testSessionIdAndPathsAreStableAndSafe() {
        let id = VNCSession.id(endpoint: "192.168.64.62:5900", username: "admin")
        XCTAssertEqual(id.count, 8)
        XCTAssertEqual(id, VNCSession.id(endpoint: "192.168.64.62:5900", username: "admin"))
        XCTAssertNotEqual(id, VNCSession.id(endpoint: "192.168.64.62:5900", username: "other"))
        XCTAssertNotEqual(id, VNCSession.id(endpoint: "127.0.0.1:5900", username: "admin"))
        XCTAssertNotEqual(id, VNCSession.id(endpoint: "192.168.64.62:5900"))
        let home = "/tmp/wrangle-home"
        XCTAssertEqual(
            VNCSession.socketPath(home: home, endpoint: "127.0.0.1:5900", username: nil),
            "/tmp/wrangle-home/vnc/session-\(VNCSession.id(endpoint: "127.0.0.1:5900")).sock")
        XCTAssertEqual(
            VNCSession.logPath(home: home, endpoint: "127.0.0.1:5900", username: nil),
            "/tmp/wrangle-home/vnc/session-\(VNCSession.id(endpoint: "127.0.0.1:5900")).log")
    }

    func testProtocolRoundTripIsOneJSONLine() {
        let request = VNCSessionRequest(
            args: ["click", "10", "20", "--observe"], cwd: "/tmp/work",
            env: ["WRANGLE_VNC_GROUNDER": "http://127.0.0.1:8090/v1"])
        let encoded = VNCSessionProtocol.encodeRequest(request)
        XCTAssertEqual(encoded.last, 0x0A)
        XCTAssertEqual(encoded.filter { $0 == 0x0A }.count, 1)
        XCTAssertEqual(VNCSessionProtocol.decodeRequest(encoded), request)

        let response = VNCSessionResponse(stdout: "screen 10x10\n", stderr: "note\n", exit: 3)
        let encodedResponse = VNCSessionProtocol.encodeResponse(response)
        XCTAssertEqual(encodedResponse.last, 0x0A)
        XCTAssertEqual(VNCSessionProtocol.decodeResponse(encodedResponse), response)
        XCTAssertNil(VNCSessionProtocol.decodeRequest(Data("not json".utf8)))
        XCTAssertNil(VNCSessionProtocol.decodeResponse(Data("{}".utf8)))
    }

    func testFilterEnvironmentKeepsOnlyNonPasswordVncVariables() {
        let env = [
            "HOME": "/Users/x",
            "PATH": "/usr/bin",
            "WRANGLE_VNC": "127.0.0.1:5900",
            "WRANGLE_VNC_USERNAME": "admin",
            "WRANGLE_VNC_PASSWORD_FILE": "/tmp/test-pass-file",
            "WRANGLE_VNC_GROUNDER": "http://127.0.0.1:8090/v1",
            "WRANGLE_VNC_SESSION": "0",
        ]
        XCTAssertEqual(
            VNCSessionProtocol.filterEnvironment(env),
            [
                "WRANGLE_VNC_USERNAME": "admin",
                "WRANGLE_VNC_GROUNDER": "http://127.0.0.1:8090/v1",
                "WRANGLE_VNC_SESSION": "0",
            ])
    }

    func testIdleTimerLogic() {
        let start = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(SessionIdle.configuredSeconds(environment: [:]), 600)
        XCTAssertEqual(SessionIdle.configuredSeconds(environment: ["WRANGLE_VNC_SESSION_IDLE": "12"]), 12)
        XCTAssertEqual(SessionIdle.configuredSeconds(environment: ["WRANGLE_VNC_SESSION_IDLE": "nope"]), 600)
        XCTAssertEqual(SessionIdle.configuredSeconds(environment: ["WRANGLE_VNC_SESSION_IDLE": "-5"]), 0)
        XCTAssertEqual(SessionIdle.remaining(lastActivity: start, now: start.addingTimeInterval(5), idle: 10), 5)
        XCTAssertEqual(SessionIdle.remaining(lastActivity: start, now: start.addingTimeInterval(20), idle: 10), 0)
        XCTAssertFalse(SessionIdle.shouldExit(lastActivity: start, now: start.addingTimeInterval(9.9), idle: 10))
        XCTAssertTrue(SessionIdle.shouldExit(lastActivity: start, now: start.addingTimeInterval(10), idle: 10))
        XCTAssertTrue(SessionIdle.shouldExit(lastActivity: start, now: start, idle: 0))
    }

    func testStaleSocketCheckDistinguishesLiveAndDeadSockets() {
        let directory = "/tmp/wrangle-session-test-\(UUID().uuidString.prefix(8))"
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let path = directory + "/test.sock"
        XCTAssertFalse(VNCSession.socketIsLive(path: path), "missing path is not live")

        // Bind and listen: the socket is live.
        let server = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(server, 0)
        var address = sockaddr_un()
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { dest in
                for (index, byte) in bytes.enumerated() { dest[index] = CChar(bitPattern: byte) }
                dest[bytes.count] = 0
            }
        }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketPointer in
                Darwin.bind(server, socketPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(listen(server, 1), 0)
        XCTAssertTrue(VNCSession.socketIsLive(path: path))

        // Close the listener: the socket file remains, but nothing answers (stale).
        close(server)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        XCTAssertFalse(VNCSession.socketIsLive(path: path))
    }
}
