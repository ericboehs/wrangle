import CoreGraphics
import CoreText
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VNCCore
import Vision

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
          observe [--match RE] [--min-confidence F] [--shot OUT.png]
                                                OCR the framebuffer into numbered refs, save them
          click X Y | click --ref N [--button left|middle|right] [--count N]
          move X Y | move --ref N
          drag X1 Y1 X2 Y2 | drag --from-ref A --to-ref B [--steps N] [--button left]
          scroll X Y | scroll --ref N [--dy N] [--dx N]   positive dy = down, positive dx = right
          type TEXT                             a literal \\n presses Return
          key COMBO                             e.g. super+return, ctrl+shift+t, Escape, F5

        Every input command also takes [--shot OUT.png] [--settle SECONDS] (default 0.5).
        Coordinates are framebuffer pixels. Exit codes: 0 ok, 2 usage, 3 no/stale observe state,
        5 connect/auth/protocol.
        """

    static func main() async {
        let code: Int32
        do {
            code = try await run(Array(CommandLine.arguments.dropFirst()))
        } catch let error as VNCUsageError {
            fail(error.message)
            code = 2
        } catch let error as VNCStateError {
            fail(error.description)
            code = 3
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

        let label = "\(endpoint.host):\(endpoint.port)"
        let home = wrangleHome()

        switch command {
        case "observe":
            let (positionals, options) = try parseCommand(
                args, valueFlags: ["--match", "--min-confidence", "--shot"], command: command)
            guard positionals.isEmpty else {
                throw VNCUsageError("usage: observe [--match RE] [--min-confidence F] [--shot OUT.png]")
            }
            let minConfidence: Double
            if let text = options["--min-confidence"] {
                guard let value = Double(text), value >= 0, value <= 1, value.isFinite else {
                    throw VNCUsageError("--min-confidence must be a number between 0 and 1")
                }
                minConfidence = value
            } else {
                minConfidence = 0.3
            }
            let match: NSRegularExpression?
            if let pattern = options["--match"] {
                do {
                    match = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
                } catch {
                    throw VNCUsageError("--match is not a valid regular expression: \(pattern)")
                }
            } else {
                match = nil
            }
            let shot = options["--shot"]
            let (client, _, server) = try await open(endpoint, password)
            defer { client.close() }
            let frame = try await waitForCompleteFrame(client)
            let image = try makeCGImage(frame)
            let boxes = try recognizeText(in: image).filter { $0.confidence >= minConfidence }
            let numbered = ObservedText.numbered(boxes)
            let hash = FrameHash.shortHash(frame)
            let state = ObserveState(
                endpoint: label, width: server.width, height: server.height, state: hash,
                timestamp: ISO8601DateFormatter().string(from: Date()), refs: numbered)
            try ObserveStateStore.save(state, home: home)
            print("screen \(server.width)x\(server.height)  refs \(numbered.count)  state \(hash)")
            for box in numbered {
                if let match {
                    let range = NSRange(box.text.startIndex..., in: box.text)
                    if match.firstMatch(in: box.text, range: range) == nil { continue }
                }
                print("  \(box.ref)  \"\(box.text)\"  at \(box.x),\(box.y) \(box.w)x\(box.h)")
            }
            if let shot {
                try writeAnnotatedPNG(frame, boxes: numbered, to: shot)
                print("shot \(shot)")
            }
            return 0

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
                args, valueFlags: ["--button", "--count", "--shot", "--settle", "--ref"], command: command)
            let button = try VNCInput.button(named: options["--button"] ?? "left")
            let count = try VNCInput.parseInt(options["--count"] ?? "1", name: "--count")
            guard count >= 1 else { throw VNCUsageError("--count must be at least 1") }
            let shot = options["--shot"]
            let settle = try settleSeconds(options["--settle"])
            let resolved = try resolveTarget(
                positionals, options, label: label, home: home, kind: "click")
            let (client, _, server) = try await open(endpoint, password)
            defer { client.close() }
            let (x, y) = try resolved.point(server)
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
                args, valueFlags: ["--shot", "--settle", "--ref"], command: command)
            let shot = options["--shot"]
            let settle = try settleSeconds(options["--settle"])
            let resolved = try resolveTarget(
                positionals, options, label: label, home: home, kind: "move")
            let (client, _, server) = try await open(endpoint, password)
            defer { client.close() }
            let (x, y) = try resolved.point(server)
            try requirePoint(x, y, server)
            try await prepareShot(client, shot)
            try client.pointer(x: x, y: y, buttons: 0)
            try await finishInput(client, shot: shot, settle: settle)
            return 0

        case "drag":
            let (positionals, options) = try parseCommand(
                args, valueFlags: ["--steps", "--button", "--shot", "--settle", "--from-ref", "--to-ref"],
                command: command)
            let steps = try VNCInput.parseInt(options["--steps"] ?? "10", name: "--steps")
            guard steps >= 1 else { throw VNCUsageError("--steps must be at least 1") }
            let button = try VNCInput.button(named: options["--button"] ?? "left")
            let shot = options["--shot"]
            let settle = try settleSeconds(options["--settle"])
            let fromRef = options["--from-ref"]
            let toRef = options["--to-ref"]
            let start: ResolvedTarget
            let finish: ResolvedTarget
            if fromRef != nil || toRef != nil {
                guard positionals.isEmpty else {
                    throw VNCUsageError("drag takes either X1 Y1 X2 Y2 or --from-ref A --to-ref B, not both")
                }
                guard let fromRef, let toRef else {
                    throw VNCUsageError("drag needs both --from-ref and --to-ref")
                }
                let state = try ObserveStateStore.load(endpoint: label, home: home)
                let a = try VNCInput.parseInt(fromRef, name: "--from-ref")
                let b = try VNCInput.parseInt(toRef, name: "--to-ref")
                let boxA = try RefResolver.box(for: a, in: state, endpoint: label)
                let boxB = try RefResolver.box(for: b, in: state, endpoint: label)
                start = .box(boxA, state: state!)
                finish = .box(boxB, state: state!)
            } else {
                guard positionals.count == 4 else {
                    throw VNCUsageError("usage: drag X1 Y1 X2 Y2 | drag --from-ref A --to-ref B [--steps N]")
                }
                start = .fixed(
                    try VNCInput.parseInt(positionals[0], name: "X1"),
                    try VNCInput.parseInt(positionals[1], name: "Y1"))
                finish = .fixed(
                    try VNCInput.parseInt(positionals[2], name: "X2"),
                    try VNCInput.parseInt(positionals[3], name: "Y2"))
            }
            let (client, _, server) = try await open(endpoint, password)
            defer { client.close() }
            let (x1, y1) = try start.point(server)
            let (x2, y2) = try finish.point(server)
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
                args, valueFlags: ["--dy", "--dx", "--shot", "--settle", "--ref"], command: command)
            let dyText = options["--dy"]
            let dxText = options["--dx"]
            let dy = try dyText.map { try VNCInput.parseInt($0, name: "--dy") } ?? (dxText == nil ? 1 : 0)
            let dx = try dxText.map { try VNCInput.parseInt($0, name: "--dx") } ?? 0
            let buttons = VNCInput.scrollButtons(dy: dy, dx: dx)
            let shot = options["--shot"]
            let settle = try settleSeconds(options["--settle"])
            let resolved = try resolveTarget(
                positionals, options, label: label, home: home, kind: "scroll")
            let (client, _, server) = try await open(endpoint, password)
            defer { client.close() }
            let (x, y) = try resolved.point(server)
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

    static func wrangleHome() -> String {
        if let home = ProcessInfo.processInfo.environment["WRANGLE_HOME"], !home.isEmpty { return home }
        return NSHomeDirectory() + "/.wrangle"
    }

    enum ResolvedTarget {
        case fixed(Int, Int)
        case box(ObservedBox, state: ObserveState)

        func point(_ server: RFBClient.ServerInit) throws -> (x: Int, y: Int) {
            switch self {
            case .fixed(let x, let y):
                return (x, y)
            case .box(let box, let state):
                return try RefResolver.point(
                    for: box, state: state, currentWidth: server.width, currentHeight: server.height)
            }
        }
    }

    static func resolveTarget(
        _ positionals: [String], _ options: [String: String], label: String, home: String, kind: String
    ) throws -> ResolvedTarget {
        if let refText = options["--ref"] {
            guard positionals.isEmpty else {
                throw VNCUsageError("\(kind) takes either X Y or --ref N, not both")
            }
            let ref = try VNCInput.parseInt(refText, name: "--ref")
            let state = try ObserveStateStore.load(endpoint: label, home: home)
            let box = try RefResolver.box(for: ref, in: state, endpoint: label)
            return .box(box, state: state!)
        }
        guard positionals.count == 2 else {
            throw VNCUsageError("usage: \(kind) X Y | \(kind) --ref N")
        }
        return .fixed(
            try VNCInput.parseInt(positionals[0], name: "X"),
            try VNCInput.parseInt(positionals[1], name: "Y"))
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

    // MARK: - OCR

    static func recognizeText(in image: CGImage) throws -> [ObservedBox] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            throw VNCTransportError("text recognition failed: \(error.localizedDescription)")
        }
        let width = Double(image.width), height = Double(image.height)
        var boxes: [ObservedBox] = []
        for observation in request.results ?? [] {
            guard let best = observation.topCandidates(1).first else { continue }
            let text = best.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            let box = observation.boundingBox
            boxes.append(
                ObservedBox(
                    text: text, confidence: (Double(best.confidence) * 100).rounded() / 100,
                    x: Int((box.minX * width).rounded()),
                    y: Int(((1 - box.maxY) * height).rounded()),
                    w: Int((box.width * width).rounded()),
                    h: Int((box.height * height).rounded())))
        }
        return boxes
    }

    // MARK: - PNG

    static func makeCGImage(_ framebuffer: Framebuffer) throws -> CGImage {
        let width = framebuffer.width
        let height = framebuffer.height
        guard width > 0, height > 0 else {
            throw VNCTransportError("cannot write an empty framebuffer")
        }
        let data = framebuffer.pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else {
            throw VNCTransportError("cannot create an image")
        }
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo,
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else {
            throw VNCTransportError("cannot create an image")
        }
        return image
    }

    static func writePNG(_ framebuffer: Framebuffer, to path: String) throws {
        try writePNG(image: try makeCGImage(framebuffer), to: path)
    }

    static func writePNG(image: CGImage, to path: String) throws {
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

    /// Draws each ref's box and number onto the framebuffer, in the same style as `annotate.swift`
    /// (the Safari screenshots): a fixed high-contrast palette cycled by ref, a numbered badge on
    /// the box's top-left corner.
    static func writeAnnotatedPNG(_ framebuffer: Framebuffer, boxes: [ObservedBox], to path: String) throws {
        let image = try makeCGImage(framebuffer)
        let width = image.width, height = image.height
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw VNCTransportError("cannot create an image for \(path)") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        let palette: [(CGFloat, CGFloat, CGFloat)] = [
            (0.90, 0.10, 0.20), (0.00, 0.45, 0.85), (0.10, 0.60, 0.20), (0.85, 0.45, 0.00),
            (0.55, 0.20, 0.75), (0.00, 0.55, 0.55), (0.80, 0.10, 0.55), (0.35, 0.35, 0.35)
        ]
        let scale = max(1.0, Double(width) / 1400.0)
        let fontSize = CGFloat(13.0 * scale)
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        for box in boxes {
            let rect = CGRect(
                x: CGFloat(box.x), y: CGFloat(height - box.y - box.h),
                width: CGFloat(box.w), height: CGFloat(box.h))
            let (r, g, b) = palette[abs(box.ref) % palette.count]
            context.setStrokeColor(red: r, green: g, blue: b, alpha: 0.95)
            context.setLineWidth(CGFloat(2.0 * scale))
            context.stroke(rect)

            let text = NSAttributedString(
                string: String(box.ref),
                attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(
                        red: 1, green: 1, blue: 1, alpha: 1)
                ])
            let line = CTLineCreateWithAttributedString(text)
            let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
            let pad = CGFloat(3.0 * scale)
            let badgeWidth = bounds.width + pad * 2
            let badgeHeight = fontSize + pad
            var badgeX = rect.minX
            var badgeY = rect.maxY - badgeHeight
            badgeX = min(max(0, badgeX), CGFloat(width) - badgeWidth)
            badgeY = min(max(0, badgeY), CGFloat(height) - badgeHeight)
            context.setFillColor(red: r, green: g, blue: b, alpha: 0.95)
            context.fill(CGRect(x: badgeX, y: badgeY, width: badgeWidth, height: badgeHeight))
            context.textPosition = CGPoint(
                x: badgeX + pad - bounds.minX,
                y: badgeY + pad / 2 + (badgeHeight - fontSize) / 2 + 1)
            CTLineDraw(line, context)
        }
        guard let output = context.makeImage() else {
            throw VNCTransportError("cannot create an image for \(path)")
        }
        try writePNG(image: output, to: path)
    }
}
