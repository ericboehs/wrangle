import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VNCCore

@main
struct WrangleVNC {
    static let usageText = """
        wrangle-vnc [--endpoint HOST:PORT] [--password-file PATH] COMMAND ...

        A headless RFB/VNC client: screenshots come from the framebuffer, input goes as RFB
        pointer and key events. Endpoint defaults to $WRANGLE_VNC; password file to
        $WRANGLE_VNC_PASSWORD_FILE (optional: None and Apple DH servers need none).

        Commands:
          info                                  print "size WxH  name NAME"
          screenshot OUT.png [--region X,Y,W,H] wait for a complete frame, write a PNG
          click X Y [--button left|middle|right] [--count N]
          move X Y
          drag X1 Y1 X2 Y2 [--steps N] [--button left]
          scroll X Y [--dy N] [--dx N]          positive dy = down, positive dx = right
          type TEXT                             a literal \\n presses Return
          key COMBO                             e.g. super+return, ctrl+shift+t, Escape, F5

        Every input command also takes [--shot OUT.png] [--settle SECONDS] (default 0.5).
        Coordinates are framebuffer pixels. Exit codes: 0 ok, 2 usage, 5 connect/auth/protocol.
        """

    static func main() async {
        let code: Int32
        do {
            code = try await run(Array(CommandLine.arguments.dropFirst()))
        } catch let error as VNCUsageError {
            fail(error.message)
            code = 2
        } catch let error as RFBError {
            fail(error.description)
            code = 5
        } catch let error as VNCTransportError {
            fail(error.message)
            code = 5
        } catch {
            fail("\(error)")
            code = 5
        }
        exit(code)
    }

    static func fail(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    static func run(_ arguments: [String]) async throws -> Int32 {
        var args = arguments
        var endpointString = ProcessInfo.processInfo.environment["WRANGLE_VNC"]
        var passwordPath = ProcessInfo.processInfo.environment["WRANGLE_VNC_PASSWORD_FILE"]

        while let first = args.first, first.hasPrefix("-") {
            if first == "--help" || first == "-h" {
                print(usageText)
                return 0
            }
            let (name, inlineValue) = splitOption(first)
            switch name {
            case "--endpoint":
                endpointString = try takeValue(name, inlineValue, from: &args)
            case "--password-file":
                passwordPath = try takeValue(name, inlineValue, from: &args)
            default:
                throw VNCUsageError("unknown option \(first)")
            }
        }
        guard let command = args.first else { throw VNCUsageError(usageText) }
        args.removeFirst()
        if command == "help" || command == "--help" || command == "-h" {
            print(usageText)
            return 0
        }
        if command == "info" {
            if !args.isEmpty { throw VNCUsageError("info takes no arguments") }
            let (client, _, server) = try await open(endpointString, passwordPath)
            defer { client.close() }
            print("size \(server.width)x\(server.height)  name \(server.name)")
            return 0
        }

        let password = try loadPassword(passwordPath)
        let endpoint = try parseEndpoint(endpointString)

        switch command {
        case "screenshot":
            let (positionals, options) = try parseCommand(
                args, valueFlags: ["--region"], command: command)
            guard positionals.count == 1 else {
                throw VNCUsageError("usage: screenshot OUT.png [--region X,Y,W,H]")
            }
            let out = positionals[0]
            let region: VNCRegion? = try options["--region"].map { text in
                guard let region = VNCRegion(parsing: text) else {
                    throw VNCUsageError("--region must be X,Y,W,H")
                }
                return region
            }
            let (client, _, server) = try await open(endpoint, password)
            defer { client.close() }
            if let region, !VNCInput.regionInBounds(region, width: server.width, height: server.height) {
                throw VNCUsageError(
                    "region \(region.x),\(region.y),\(region.width),\(region.height) is outside the \(server.width)x\(server.height) framebuffer")
            }
            let frame = try await waitForCompleteFrame(client)
            let image: Framebuffer
            if let region, let rect = region.rect(width: frame.width, height: frame.height) {
                image = frame.cropped(to: rect)
            } else {
                image = frame
            }
            try writePNG(image, to: out)
            print("shot \(out) \(image.width)x\(image.height)")
            return 0

        case "click":
            let (positionals, options) = try parseCommand(
                args, valueFlags: ["--button", "--count", "--shot", "--settle"], command: command)
            guard positionals.count == 2 else {
                throw VNCUsageError("usage: click X Y [--button left|middle|right] [--count N]")
            }
            let x = try VNCInput.parseInt(positionals[0], name: "X")
            let y = try VNCInput.parseInt(positionals[1], name: "Y")
            let button = try VNCInput.button(named: options["--button"] ?? "left")
            let count = try VNCInput.parseInt(options["--count"] ?? "1", name: "--count")
            guard count >= 1 else { throw VNCUsageError("--count must be at least 1") }
            let shot = options["--shot"]
            let settle = try settleSeconds(options["--settle"])
            let (client, _, server) = try await open(endpoint, password)
            defer { client.close() }
            try requirePoint(x, y, server)
            try await prepareShot(client, shot)
            try client.pointer(x: x, y: y, buttons: 0)
            for _ in 0..<count {
                try client.pointer(x: x, y: y, buttons: button)
                try client.pointer(x: x, y: y, buttons: 0)
            }
            try await finishInput(client, shot: shot, settle: settle)
            return 0

        case "move":
            let (positionals, options) = try parseCommand(
                args, valueFlags: ["--shot", "--settle"], command: command)
            guard positionals.count == 2 else { throw VNCUsageError("usage: move X Y") }
            let x = try VNCInput.parseInt(positionals[0], name: "X")
            let y = try VNCInput.parseInt(positionals[1], name: "Y")
            let shot = options["--shot"]
            let settle = try settleSeconds(options["--settle"])
            let (client, _, server) = try await open(endpoint, password)
            defer { client.close() }
            try requirePoint(x, y, server)
            try await prepareShot(client, shot)
            try client.pointer(x: x, y: y, buttons: 0)
            try await finishInput(client, shot: shot, settle: settle)
            return 0

        case "drag":
            let (positionals, options) = try parseCommand(
                args, valueFlags: ["--steps", "--button", "--shot", "--settle"], command: command)
            guard positionals.count == 4 else {
                throw VNCUsageError("usage: drag X1 Y1 X2 Y2 [--steps N] [--button left]")
            }
            let x1 = try VNCInput.parseInt(positionals[0], name: "X1")
            let y1 = try VNCInput.parseInt(positionals[1], name: "Y1")
            let x2 = try VNCInput.parseInt(positionals[2], name: "X2")
            let y2 = try VNCInput.parseInt(positionals[3], name: "Y2")
            let steps = try VNCInput.parseInt(options["--steps"] ?? "10", name: "--steps")
            guard steps >= 1 else { throw VNCUsageError("--steps must be at least 1") }
            let button = try VNCInput.button(named: options["--button"] ?? "left")
            let shot = options["--shot"]
            let settle = try settleSeconds(options["--settle"])
            let (client, _, server) = try await open(endpoint, password)
            defer { client.close() }
            try requirePoint(x1, y1, server)
            try requirePoint(x2, y2, server)
            try await prepareShot(client, shot)
            try client.pointer(x: x1, y: y1, buttons: 0)
            try client.pointer(x: x1, y: y1, buttons: button)
            for step in 1...steps {
                let x = x1 + (x2 - x1) * step / steps
                let y = y1 + (y2 - y1) * step / steps
                try client.pointer(x: x, y: y, buttons: button)
                try await Task.sleep(nanoseconds: 15_000_000)
            }
            try client.pointer(x: x2, y: y2, buttons: 0)
            try await finishInput(client, shot: shot, settle: settle)
            return 0

        case "scroll":
            let (positionals, options) = try parseCommand(
                args, valueFlags: ["--dy", "--dx", "--shot", "--settle"], command: command)
            guard positionals.count == 2 else {
                throw VNCUsageError("usage: scroll X Y [--dy N] [--dx N]")
            }
            let x = try VNCInput.parseInt(positionals[0], name: "X")
            let y = try VNCInput.parseInt(positionals[1], name: "Y")
            let dyText = options["--dy"]
            let dxText = options["--dx"]
            let dy = try dyText.map { try VNCInput.parseInt($0, name: "--dy") } ?? (dxText == nil ? 1 : 0)
            let dx = try dxText.map { try VNCInput.parseInt($0, name: "--dx") } ?? 0
            let buttons = VNCInput.scrollButtons(dy: dy, dx: dx)
            let shot = options["--shot"]
            let settle = try settleSeconds(options["--settle"])
            let (client, _, server) = try await open(endpoint, password)
            defer { client.close() }
            try requirePoint(x, y, server)
            try await prepareShot(client, shot)
            try client.pointer(x: x, y: y, buttons: 0)
            for button in buttons {
                try client.pointer(x: x, y: y, buttons: button)
                try client.pointer(x: x, y: y, buttons: 0)
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            try await finishInput(client, shot: shot, settle: settle)
            return 0

        case "type":
            let (positionals, options) = try parseCommand(
                args, valueFlags: ["--shot", "--settle"], command: command)
            guard positionals.count == 1 else { throw VNCUsageError("usage: type TEXT") }
            let keysyms = try VNCInput.parseTextKeysyms(positionals[0])
            let shot = options["--shot"]
            let settle = try settleSeconds(options["--settle"])
            let (client, _, _) = try await open(endpoint, password)
            defer { client.close() }
            try await prepareShot(client, shot)
            for keysym in keysyms {
                try client.key(keysym, down: true)
                try client.key(keysym, down: false)
            }
            try await finishInput(client, shot: shot, settle: settle)
            return 0

        case "key":
            let (positionals, options) = try parseCommand(
                args, valueFlags: ["--shot", "--settle"], command: command)
            guard positionals.count == 1 else { throw VNCUsageError("usage: key COMBO") }
            let keysyms = try VNCInput.parseKeyCombo(positionals[0])
            let shot = options["--shot"]
            let settle = try settleSeconds(options["--settle"])
            let (client, _, _) = try await open(endpoint, password)
            defer { client.close() }
            try await prepareShot(client, shot)
            for keysym in keysyms { try client.key(keysym, down: true) }
            for keysym in keysyms.reversed() { try client.key(keysym, down: false) }
            try await finishInput(client, shot: shot, settle: settle)
            return 0

        default:
            throw VNCUsageError("unknown command \(command)\n\n\(usageText)")
        }
    }

    // MARK: - arguments

    static func splitOption(_ option: String) -> (String, String?) {
        if let equals = option.firstIndex(of: "=") {
            return (String(option[..<equals]), String(option[option.index(after: equals)...]))
        }
        return (option, nil)
    }

    static func takeValue(_ name: String, _ inlineValue: String?, from args: inout [String]) throws -> String {
        args.removeFirst()
        if let inlineValue { return inlineValue }
        guard !args.isEmpty else { throw VNCUsageError("\(name) needs a value") }
        return args.removeFirst()
    }

    static func parseCommand(
        _ args: [String], valueFlags: Set<String>, command: String
    ) throws -> (positionals: [String], options: [String: String]) {
        var positionals: [String] = []
        var options: [String: String] = [:]
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg.hasPrefix("--") {
                let (name, inlineValue) = splitOption(arg)
                guard valueFlags.contains(name) else {
                    throw VNCUsageError("unknown option \(arg) for \(command)")
                }
                if let inlineValue {
                    options[name] = inlineValue
                } else {
                    guard index + 1 < args.count else { throw VNCUsageError("\(name) needs a value") }
                    index += 1
                    options[name] = args[index]
                }
            } else {
                positionals.append(arg)
            }
            index += 1
        }
        return (positionals, options)
    }

    static func settleSeconds(_ text: String?) throws -> Double {
        guard let text else { return 0.5 }
        guard let value = Double(text), value >= 0, value.isFinite else {
            throw VNCUsageError("--settle must be a non-negative number of seconds")
        }
        return value
    }

    static func parseEndpoint(_ text: String?) throws -> VNCEndpoint {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw VNCUsageError("no endpoint: pass --endpoint HOST:PORT or set WRANGLE_VNC")
        }
        guard let endpoint = VNCEndpoint(parsing: text) else {
            throw VNCUsageError("endpoint must be HOST:PORT, got \(text)")
        }
        return endpoint
    }

    static func loadPassword(_ path: String?) throws -> String? {
        guard let path, !path.isEmpty else { return nil }
        guard FileManager.default.fileExists(atPath: path) else {
            throw VNCUsageError("password file not found: \(path)")
        }
        guard let data = FileManager.default.contents(atPath: path),
            let text = String(data: data, encoding: .utf8)
        else {
            throw VNCUsageError("cannot read password file: \(path)")
        }
        var password = text
        while password.hasSuffix("\n") || password.hasSuffix("\r") { password.removeLast() }
        return password
    }

    // MARK: - connection

    static func open(
        _ endpointString: String?, _ passwordPath: String?
    ) async throws -> (RFBClient, TCPTransport, RFBClient.ServerInit) {
        let endpoint = try parseEndpoint(endpointString)
        let password = try loadPassword(passwordPath)
        return try await open(endpoint, password)
    }

    static func open(
        _ endpoint: VNCEndpoint, _ password: String?
    ) async throws -> (RFBClient, TCPTransport, RFBClient.ServerInit) {
        let transport = try TCPTransport(host: endpoint.host, port: endpoint.port)
        let client = RFBClient(transport: transport, vncPassword: password)
        do {
            let server = try await client.connect()
            return (client, transport, server)
        } catch {
            client.close()
            throw error
        }
    }

    static func requirePoint(_ x: Int, _ y: Int, _ server: RFBClient.ServerInit) throws {
        guard VNCInput.pointInBounds(x: x, y: y, width: server.width, height: server.height) else {
            throw VNCUsageError("point \(x),\(y) is outside the \(server.width)x\(server.height) framebuffer")
        }
    }

    // MARK: - framing and input

    /// With --shot, read the initial frame before acting so the stream is drained, then wait for a
    /// fresh full frame after the input and settle.
    static func prepareShot(_ client: RFBClient, _ shot: String?) async throws {
        guard shot != nil else { return }
        _ = try await waitForCompleteFrame(client)
    }

    static func finishInput(_ client: RFBClient, shot: String?, settle: Double) async throws {
        guard let shot else {
            // Give the kernel a moment to deliver the events before the socket closes.
            try await Task.sleep(nanoseconds: 150_000_000)
            return
        }
        if settle > 0 {
            try await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000))
        }
        try client.requestFullUpdate()
        let frame = try await waitForCompleteFrame(client)
        try writePNG(frame, to: shot)
        print("shot \(shot) \(frame.width)x\(frame.height)")
    }

    /// Reads updates until every pixel of the current screen has been painted since the last clear.
    static func waitForCompleteFrame(_ client: RFBClient, timeout: TimeInterval = 20) async throws -> Framebuffer {
        client.withFramebuffer { $0.clearDirty() }
        let deadline = Date().addingTimeInterval(timeout)
        var covered: [UInt8] = []
        var coveredWidth = 0
        var coveredHeight = 0
        while true {
            if Date() > deadline {
                throw VNCTransportError("timed out waiting for a complete framebuffer")
            }
            let message = try await client.readMessage()
            guard case .framebufferUpdate = message else { continue }
            let (dirty, width, height) = client.withFramebuffer { screen -> ([Framebuffer.Rect], Int, Int) in
                let rects = screen.dirty
                screen.clearDirty()
                return (rects, screen.width, screen.height)
            }
            guard width > 0, height > 0 else { continue }
            if width != coveredWidth || height != coveredHeight || covered.isEmpty {
                coveredWidth = width
                coveredHeight = height
                covered = [UInt8](repeating: 0, count: width * height)
            }
            for rect in dirty {
                guard let clip = rect.clipped(width: width, height: height) else { continue }
                for y in clip.y..<(clip.y + clip.height) {
                    let row = y * width
                    for x in clip.x..<(clip.x + clip.width) { covered[row + x] = 1 }
                }
            }
            if !covered.contains(0) {
                return client.withFramebuffer { $0 }
            }
        }
    }

    // MARK: - PNG

    static func writePNG(_ framebuffer: Framebuffer, to path: String) throws {
        let width = framebuffer.width
        let height = framebuffer.height
        guard width > 0, height > 0 else {
            throw VNCTransportError("cannot write an empty framebuffer")
        }
        let data = framebuffer.pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else {
            throw VNCTransportError("cannot create an image for \(path)")
        }
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo,
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else {
            throw VNCTransportError("cannot create an image for \(path)")
        }
        guard
            let destination = CGImageDestinationCreateWithURL(
                URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)
        else {
            throw VNCTransportError("cannot write \(path)")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw VNCTransportError("cannot write \(path)")
        }
    }
}
