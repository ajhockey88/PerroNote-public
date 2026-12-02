import FluidAudio
import Foundation

// Usage: wordtest <audio> <names comma-separated> <tags comma-separated> <outdir>
let args = CommandLine.arguments
let audio = URL(fileURLWithPath: args[1])
let names = args[2].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
let tags = args[3].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
let outDir = URL(fileURLWithPath: args[4])
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func save(_ name: String, _ words: [TimedWord]) throws {
    try JSONEncoder().encode(words).write(to: outDir.appendingPathComponent("\(name).json"))
    print("saved \(name): \(words.count) words")
}

let models = try await AsrModels.downloadAndLoad(version: .ultra)
let manager = AsrManager(config: .default)
try await manager.loadModels(models)
var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
let t0 = Date()
let result = try await manager.transcribe(audio, decoderState: &state)
print("transcribed in \(Int(Date().timeIntervalSince(t0)))s")
let tokens = result.tokenTimings ?? []
let base = buildWordTimings(from: tokens).map { TimedWord(text: $0.word, start: $0.startTime, end: $0.endTime) }
try save("0-no-word-list", base)

// 1.7 (41)/(42): every name from meetings and voices plus tags, default settings, at least 3 letters.
var seen = Set<String>()
let oldTerms = (names + tags).filter { $0.count >= 3 && seen.insert($0.lowercased()).inserted }
    .map { CustomVocabularyTerm(text: $0) }
if let w = await WordListener.apply(oldTerms, config: nil, fileURL: audio, tokens: tokens) { try save("1-old-41-42", w) }

let strict = VocabularyRescorer.Config(shortTermCbwTaperPivot: 5, shortTermCbwTaperExponent: 2.0,
    spotterRescueMinSimilarity: 0.30, spotterRescueMultiWordMinSimilarity: 0.50, spotterRescueEnabled: false)

// 1.7 (43) with "Use saved people's names" turned on: full names of 5+ letters, stricter match.
seen = []
let newNames = names.filter { $0.count >= 5 && seen.insert($0.lowercased()).inserted }
    .map { CustomVocabularyTerm(text: $0, minSimilarity: 0.75) }
if let w = await WordListener.apply(newNames, config: strict, fileURL: audio, tokens: tokens) { try save("2-new-43-names-on", w) }

// 1.7 (43) with names and tags both turned on.
let newBoth = newNames + tags.filter { $0.count >= 5 && seen.insert($0.lowercased()).inserted }
    .map { CustomVocabularyTerm(text: $0, minSimilarity: 0.75) }
if let w = await WordListener.apply(newBoth, config: strict, fileURL: audio, tokens: tokens) { try save("3-new-43-names-and-tags-on", w) }
