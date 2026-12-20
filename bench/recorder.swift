// Records the main display to an H.264 .mp4 with ScreenCaptureKit, the cursor included, until it
// receives SIGINT or SIGTERM, then finishes the file so it always plays. Scaled to WIDTH (default
// 1280) at up to WRANGLE_RECORD_FPS frames a second (default 60, so the overlay's 60 Hz pointer
// glide, ripples and fades play smoothly). ScreenCaptureKit only sends a frame when the screen
// changes, so a mostly still run stays small; the bitrate scales with the frame rate.
//
//   recorder OUTPUT.mp4 [WIDTH]
import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit

let fps = min(max(Int(ProcessInfo.processInfo.environment["WRANGLE_RECORD_FPS"] ?? "") ?? 60, 5), 60)

final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate {
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    var stream: SCStream?
    var started = false
    let queue = DispatchQueue(label: "recorder")

    init(url: URL, width: Int, height: Int) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 1_500_000 + fps * 60_000,
                                              AVVideoMaxKeyFrameIntervalKey: fps * 4,
                                              AVVideoExpectedSourceFrameRateKey: fps]
        ])
        input.expectsMediaDataInRealTime = true
        writer.add(input)
        super.init()
    }

    func start(display: SCDisplay, width: Int, height: Int) async throws {
        let configuration = SCStreamConfiguration()
        configuration.width = width
        configuration.height = height
        // When the overlay draws the pointer (WRANGLE_OVERLAY_CURSOR=1, a VM run), the system cursor
        // would make a second one in the video.
        configuration.showsCursor = ProcessInfo.processInfo.environment["WRANGLE_OVERLAY_CURSOR"] != "1"
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        configuration.queueDepth = 6
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, buffer.isValid, complete(buffer) else { return }
        if !started {
            writer.startWriting()
            writer.startSession(atSourceTime: buffer.presentationTimeStamp)
            started = true
        }
        if input.isReadyForMoreMediaData { input.append(buffer) }
    }

    // ScreenCaptureKit also delivers idle/blank status frames; only complete ones carry pixels.
    func complete(_ buffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]], let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete
    }

    func finish() async {
        try? await stream?.stopCapture()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async {
                guard self.started else { done.resume(); return }
                self.input.markAsFinished()
                self.writer.finishWriting { done.resume() }
            }
        }
    }
}

let arguments = CommandLine.arguments
guard arguments.count > 1 else {
    FileHandle.standardError.write("usage: recorder OUTPUT.mp4 [WIDTH]\n".data(using: .utf8)!)
    exit(2)
}
let output = URL(fileURLWithPath: arguments[1])
try? FileManager.default.removeItem(at: output)
let requestedWidth = arguments.count > 2 ? Int(arguments[2]) ?? 1280 : 1280

signal(SIGINT, SIG_IGN)
signal(SIGTERM, SIG_IGN)
var sources: [DispatchSourceSignal] = []

Task {
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { throw NSError(domain: "recorder", code: 1) }
        let width = min(requestedWidth, display.width) / 2 * 2
        let height = Int(Double(display.height) * Double(width) / Double(display.width)) / 2 * 2
        let recorder = try Recorder(url: output, width: width, height: height)
        try await recorder.start(display: display, width: width, height: height)
        for number in [SIGINT, SIGTERM] {
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler {
                Task {
                    await recorder.finish()
                    exit(0)
                }
            }
            source.resume()
            sources.append(source)
        }
    } catch {
        FileHandle.standardError.write("recorder: \(error)\n".data(using: .utf8)!)
        exit(1)
    }
}
dispatchMain()
