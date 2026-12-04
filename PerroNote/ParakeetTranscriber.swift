import AVFoundation
import FluidAudio
import Foundation
import UIKit

/// Speech to text with NVIDIA's Parakeet models, run through FluidAudio on the phone. They cope much better
/// than Apple's built-in recognizer with room recordings and several people talking. Each model downloads
/// once the first time it is used; the audio itself never leaves the phone.
///
/// - `.ultra` (Parakeet Ultra, about 630 MB): a retrained Parakeet v3, the most accurate, especially on
///   long calls and harder audio. The default.
/// - `.v2` (Parakeet v2, English only, about half a gigabyte): the model PerroNote used before 1.7 (37).
enum ParakeetTranscriber {
    static func transcribe(fileURL: URL, version: AsrModelVersion,
                           vocabulary: [Vocabulary.Word] = []) async throws -> TranscriptionResult {
        let result: ASRResult
        do {
            let models = try await AsrModels.downloadAndLoad(version: version)
            let manager = AsrManager(config: .default)
            try await manager.loadModels(models)
            var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
            result = try await manager.transcribe(fileURL, decoderState: &state)
        }

        let tokens = result.tokenTimings ?? []
        var words = buildWordTimings(from: tokens).map {
            TimedWord(text: $0.word, start: $0.startTime, end: $0.endTime)
        }
        var text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !vocabulary.isEmpty, !tokens.isEmpty,
           let boosted = await WordListener.apply(vocabulary, fileURL: fileURL, tokens: tokens), !boosted.isEmpty {
            words = boosted
            text = boosted.map(\.text).joined(separator: " ")
        }
        return TranscriptionResult(text: text, words: words)
    }
}

/// Words to listen for: a small CTC model listens to the audio again for the names and terms in the list, and
/// swaps them in where Parakeet wrote something that sounds alike ("in tune" becomes "Intune"). Runs on the phone.
/// Works a few minutes of audio at a time to keep memory low. Any failure leaves the transcript as it was.
enum WordListener {
    /// Names of people in your meetings. A word in the list never replaces one of these ("Chris" stays Chris
    /// even though it sounds a bit like CORAS). Set by the caller for the length of a transcription.
    @TaskLocal static var keep: Set<String> = []
    private static let segmentSeconds = 180.0
    private static let margin = 0.5

    static func apply(_ vocabulary: [Vocabulary.Word], fileURL: URL, tokens: [TokenTiming]) async -> [TimedWord]? {
        // Names picked up automatically must clear a higher bar than words you typed yourself.
        let terms = vocabulary.map {
            CustomVocabularyTerm(text: $0.text, aliases: $0.aliases.isEmpty ? nil : $0.aliases,
                                 minSimilarity: $0.auto == true ? 0.75 : 0.7)
        }
        // Only the exact ways a word was heard ("chorus" for CORAS) may replace a name or an everyday word.
        let heardAs = Set(vocabulary.flatMap { $0.aliases }.map(key))
        let names = Set(keep.map(key))
        let distinct = Set(tokens.isEmpty ? [] : buildWordTimings(from: tokens).map { key($0.word) })
        let everyday = await MainActor.run { Set(distinct.filter(isDictionaryWord)) }
        let protected: (String) -> Bool = { names.contains($0) || everyday.contains($0) }
        // FluidAudio's settings for lists with short words (names like Dan or Emily): short terms need real
        // acoustic evidence instead of winning on the boost alone, and the acoustic "rescue" pass, which
        // turned "email" into "Emily" and "any" into "Anthony", is off.
        let strict = VocabularyRescorer.Config(
            shortTermCbwTaperPivot: 5,
            shortTermCbwTaperExponent: 2.0,
            spotterRescueMinSimilarity: 0.30,
            spotterRescueMultiWordMinSimilarity: 0.50,
            spotterRescueEnabled: false)
        guard let ctc = try? await CtcModels.downloadAndLoad(),
              let session = try? await VocabularyBoostingSession(
                  vocabulary: CustomVocabularyContext(terms: terms), ctcModels: ctc, config: strict),
              let file = try? AVAudioFile(forReading: fileURL) else { return nil }
        let rate = file.processingFormat.sampleRate
        let converter = AudioConverter()

        var out: [TimedWord] = []
        for segment in segments(tokens) {
            let segWords = buildWordTimings(from: segment).map {
                TimedWord(text: $0.word, start: $0.startTime, end: $0.endTime)
            }
            guard let first = segment.first, let last = segment.last else { continue }
            let offset = max(0, first.startTime - margin)
            let end = last.endTime + margin
            guard let samples = read(file, from: offset, to: end, rate: rate, converter: converter), !samples.isEmpty else {
                out += segWords
                continue
            }
            let local = segment.map {
                TokenTiming(token: $0.token, tokenId: $0.tokenId, startTime: $0.startTime - offset,
                            endTime: $0.endTime - offset, confidence: $0.confidence)
            }
            let original = segWords.map(\.text).joined(separator: " ")
            if let rescored = await session.rescore(text: original, tokenTimings: local, audioSamples: samples),
               rescored.wasModified {
                out += merge(segWords, into: rescored.text, heardAs: heardAs, protected: protected)
            } else {
                out += segWords
            }
        }
        return out
    }

    /// Cuts the tokens into pieces of about three minutes, always at the start of a word.
    private static func segments(_ tokens: [TokenTiming]) -> [[TokenTiming]] {
        var result: [[TokenTiming]] = []
        var current: [TokenTiming] = []
        for t in tokens {
            let startsWord = t.token.hasPrefix("\u{2581}") || t.token.hasPrefix(" ")
            if startsWord, let first = current.first, t.startTime - first.startTime >= segmentSeconds {
                result.append(current)
                current = []
            }
            current.append(t)
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    private static func read(_ file: AVAudioFile, from start: Double, to end: Double, rate: Double,
                             converter: AudioConverter) -> [Float]? {
        let from = AVAudioFramePosition(start * rate)
        let count = AVAudioFrameCount(max(0, min(Double(file.length), end * rate) - Double(from)))
        guard count > 0, from < file.length,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count) else { return nil }
        file.framePosition = from
        do {
            try file.read(into: buffer, frameCount: count)
            return try converter.resampleBuffer(buffer)
        } catch {
            return nil
        }
    }

    /// The rescorer rebuilds its text without Parakeet's punctuation and capitals, so a word it didn't change
    /// keeps its original spelling, unless the list gave it capitals ("intune" becomes "Intune").
    static func keepPunctuation(_ original: String, _ rescored: String) -> String {
        let core = rescored.trimmingCharacters(in: .punctuationCharacters)
        let oldCore = original.trimmingCharacters(in: .punctuationCharacters)
        guard core != oldCore, core.contains(where: \.isUppercase),
              core.filter(\.isUppercase).count > oldCore.filter(\.isUppercase).count,
              let r = original.range(of: oldCore) else { return original }
        return original.replacingCharacters(in: r, with: core)
    }

    /// Lines the rescored text up with the timed words and swaps in the changed words, keeping their times.
    /// Unchanged words keep their own times; a changed stretch shares the time of the words it replaced.
    static func key(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " } }

    /// True for an ordinary English word ("service", "planner", "more"), which a listed word must not replace
    /// unless it is one of the ways that word was heard.
    @MainActor private static func isDictionaryWord(_ word: String) -> Bool {
        guard word.count >= 2, !word.contains(" ") else { return false }
        let range = UITextChecker().rangeOfMisspelledWord(in: word, range: NSRange(location: 0, length: (word as NSString).length),
                                                          startingAt: 0, wrap: false, language: "en_US")
        return range.location == NSNotFound
    }

    static func merge(_ words: [TimedWord], into text: String, heardAs: Set<String> = [],
                      protected: (String) -> Bool = { _ in false }) -> [TimedWord] {
        let old = words.map(\.text)
        let new = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !new.isEmpty, old != new, old.count * new.count <= 4_000_000 else { return words }
        func key(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let a = old.map(key), b = new.map(key)
        let n = a.count, m = b.count
        // Longest common subsequence table, from the end.
        var table = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var out: [TimedWord] = []
        var i = 0, j = 0
        var hunkOld: [TimedWord] = [], hunkNew: [String] = []
        // Words Parakeet capitalized in mid-sentence are names it recognized ("Karen"); a listed name
        // must not overwrite them ("Kameron") unless that is exactly how the listed name was heard.
        var namedOld = false
        func isName(_ index: Int) -> Bool {
            guard index > 0, let c = words[index].text.first, c.isUppercase, words[index].text.count >= 3,
                  words[index].text != "I'm", words[index].text != "I'll" else { return false }
            let previous = words[index - 1].text
            return !(previous.hasSuffix(".") || previous.hasSuffix("?") || previous.hasSuffix("!"))
        }
        func flush() {
            defer { hunkOld = []; hunkNew = []; namedOld = false }
            guard !hunkOld.isEmpty else { return }           // nothing to take times from: drop the insertion
            guard !hunkNew.isEmpty else { out += hunkOld; return }  // never drop words
            // A name or everyday word stays unless it is exactly how a listed word was heard.
            let heard = hunkOld.map { key($0.text) }
            if !heardAs.contains(heard.joined(separator: " ")), namedOld || heard.contains(where: protected) {
                out += hunkOld; return
            }
            let start = hunkOld.first!.start, end = hunkOld.last!.end
            let step = (end - start) / Double(hunkNew.count)
            for (k, w) in hunkNew.enumerated() {
                out.append(TimedWord(text: w, start: start + step * Double(k), end: start + step * Double(k + 1)))
            }
        }
        while i < n || j < m {
            if i < n, j < m, a[i] == b[j] {
                flush()
                out.append(TimedWord(text: keepPunctuation(words[i].text, new[j]), start: words[i].start, end: words[i].end))
                i += 1; j += 1
            } else if j < m, i == n || table[i][j + 1] >= table[i + 1][j] {
                hunkNew.append(new[j]); j += 1
            } else {
                if isName(i) { namedOld = true }
                hunkOld.append(words[i]); i += 1
            }
        }
        flush()
        return out
    }
}
