import Foundation
import Testing
@testable import VoiceCore

@Suite struct SpeechModelTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "model-\(UUID().uuidString)")

    private func write(_ name: String, _ text: String) throws {
        let file = folder.appending(path: name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    /// A made-up model, listed as it is now.
    private func model() throws -> SpeechModel {
        try write("Encoder.mlmodelc/model.mil", "model")
        try write("vocab.json", "{}")
        try write("config.json", "not loaded, so anything")
        try write("Encoder.mlmodelc/.DS_Store", "x")
        let names = ["Encoder.mlmodelc/model.mil", "vocab.json"]
        return SpeechModel(revision: "abc", files: names.reduce(into: [:]) {
            $0[$1] = Seal.digest(folder.appending(path: $1).path)
        })
    }

    @Test func onlyTheVeryModelIsLoaded() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try model()
        try model.check(folder)
        try write("vocab.json", #"{"1": "yes"}"#)
        #expect { try model.check(folder) } throws: { $0.localizedDescription.contains("Delete that folder") }
        try FileManager.default.removeItem(at: folder.appending(path: "vocab.json"))
        #expect(throws: Refusal.self) { try model.check(folder) }
    }

    /// CoreML and FluidAudio load some files by name when they are there.
    @Test func anExtraPartInOtherLetterCaseIsRefused() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try model()
        try write("CtcHead.MLMODELC/model.mil", "x")
        #expect(throws: Refusal.self) { try model.check(folder) }
    }

    @Test func anExtraPartOfAModelIsRefused() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try model()
        try write("CtcHead.mlmodelc/model.mil", "x")
        #expect(throws: Refusal.self) { try model.check(folder) }
        let extra = folder.appending(path: "CtcHead.mlmodelc")
        try FileManager.default.removeItem(at: extra)
        try model.check(folder)
        try FileManager.default.createSymbolicLink(at: extra, withDestinationURL: folder.appending(path: "Encoder.mlmodelc"))
        #expect(throws: Refusal.self) { try model.check(folder) }
    }

    @Test func theListIsWhole() {
        let model = SpeechModel.parakeetUltra
        #expect(model.revision.count == 40 && model.files.values.allSatisfy { $0.count == 64 })
        for part in ["Preprocessor", "Encoder", "Decoder", "JointDecisionv3"] {
            #expect(model.files["\(part).mlmodelc/weights/weight.bin"] != nil)
        }
        #expect(model.files["parakeet_vocab.json"] != nil)
    }

    @Test func variablesThatSendTheDownloadElsewhereAreForgotten() {
        #expect(["REGISTRY_URL", "MODEL_REGISTRY_URL", "FLUID_SPOTTER_RESCUE", "FLUIDAUDIO_BIAS_LOG",
                 "TDT_EMISSION_DELAY_FRAMES"].allSatisfy(SpeechModel.redirects))
        #expect(!["PATH", "HF_TOKEN", "https_proxy"].contains(where: SpeechModel.redirects))
    }
}
