import FluidAudio
import Foundation

/// Speech to text with NVIDIA's Parakeet models, run through FluidAudio on the phone. They cope much better
/// than Apple's built-in recognizer with room recordings and several people talking. Each model downloads
/// once the first time it is used; the audio itself never leaves the phone.
///
/// - `.ultra` (Parakeet Ultra, about 630 MB): a retrained Parakeet v3, the most accurate, especially on
///   long calls and harder audio. The default.
/// - `.v2` (Parakeet v2, English only, about half a gigabyte): the model PerroNote used before 1.7 (37).
enum ParakeetTranscriber {
    static func transcribe(fileURL: URL, version: AsrModelVersion) async throws -> TranscriptionResult {
        let models = try await AsrModels.downloadAndLoad(version: version)
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(fileURL, decoderState: &state)

        let words = buildWordTimings(from: result.tokenTimings ?? []).map {
            TimedWord(text: $0.word, start: $0.startTime, end: $0.endTime)
        }
        return TranscriptionResult(text: result.text.trimmingCharacters(in: .whitespacesAndNewlines), words: words)
    }
}
