//
//  KokoroExample.swift
//  Easydict
//
//  Adapted from HartonEnglish's Speech.swift and KokoroFrontend.swift.
//

import AVFoundation
import CoreML
import Foundation
import SherpaOnnx

// MARK: - KokoroExample

/// A button owns its request. A cancelled lookup must never start late playback.
@objc
final class KokoroExample: NSObject {
    // MARK: Lifecycle

    deinit { task?.cancel() }

    // MARK: Internal

    @objc
    func cancel() {
        task?.cancel()
        task = nil
    }

    @objc
    func generate(_ sentence: String, completion: @escaping (URL?) -> ()) {
        cancel()
        task = Task { @MainActor in
            let url = try? await KokoroSpeech.shared.audio(sentence)
            guard !Task.isCancelled else { return }
            completion(url)
        }
    }

    // MARK: Private

    private var task: Task<(), Never>?
}

// MARK: - KokoroSpeech

/// Serialize inference and keep the US Heart voice warm between lookups.
actor KokoroSpeech {
    // MARK: Lifecycle

    init(
        model: URL = URL.applicationSupportDirectory.appending(path: "EasydictPlus/kokoro-v1.0-fp32"),
        cache: URL = URL.cachesDirectory.appending(path: "EasydictPlus/heart-v1")
    ) {
        self.model = model
        self.cache = cache
        self.g2p = KokoroG2P(resources: model.appending(path: "KokoroG2P"))
    }

    // MARK: Internal

    static let shared = KokoroSpeech()

    func audio(_ sentence: String) throws -> URL {
        try Task.checkCancellation()
        guard !sentence.isEmpty, sentence.count <= 300 else { throw KokoroError.invalidAudio }
        let fm = FileManager.default
        let url = cache.appending(path: sentence.md5() + ".wav")
        if fm.fileExists(atPath: url.path) {
            if let clip = try? AVAudioPlayer(contentsOf: url), clip.duration > 0 { return url }
            try fm.removeItem(at: url)
        }
        try load()
        unloadTask?.cancel()
        unloadTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(90))
            if !Task.isCancelled { await self?.unload() }
        }
        guard let engine else { throw KokoroError.modelNotInstalled }
        let spoken = KokoroText.prepare(sentence)
        let tokens = try lexicon.tokens(for: spoken) { word in
            guard let phones = try g2p.pronunciation(of: word), phones.allSatisfy(symbols.contains) else { return nil }
            return phones
        }
        guard !tokens.isEmpty, tokens.count < 500 else { throw KokoroError.invalidAudio }
        try Task.checkCancellation()
        let config = SherpaOnnxGenerationConfigSwift(sid: 3, tokens: [tokens])
        let audio = engine.generateWithConfig(text: spoken, config: config, callback: nil, arg: nil)
        try Task.checkCancellation()
        let samples = audio.samples
        guard samples.allSatisfy(\.isFinite),
              samples.contains(where: { abs($0) > 0.001 }) else { throw KokoroError.invalidAudio }
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        let temporary = cache.appending(path: ".\(UUID().uuidString).wav")
        defer { try? fm.removeItem(at: temporary) }
        guard audio.save(filename: temporary.path) == 1 else { throw KokoroError.invalidAudio }
        try fm.moveItem(at: temporary, to: url)
        let files = try fm.contentsOfDirectory(at: cache, includingPropertiesForKeys: [.contentModificationDateKey])
            .filter { $0.pathExtension == "wav" && $0 != url }
        if files.count >= 64 {
            func date(_ file: URL) -> Date {
                (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ??
                    .distantPast
            }
            for file in files.sorted(by: { date($0) > date($1) }).dropFirst(63) { try? fm.removeItem(at: file) }
        }
        return url
    }

    // MARK: Private

    private static let files = ["model.onnx", "voices.bin", "tokens.txt", "lexicon-us-en.txt"]

    private let model: URL
    private let cache: URL
    private var engine: SherpaOnnxOfflineTtsWrapper?
    private var lexicon = KokoroLexicon()
    private var symbols = Set<String>()
    private let g2p: KokoroG2P
    private var unloadTask: Task<(), Never>?

    private func load() throws {
        guard engine == nil else { return }
        for name in Self.files {
            guard let size = try model.appending(path: name).resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size > 0 else { throw KokoroError.modelNotInstalled }
        }
        let paths = ["lexicon-us-en.txt", "english-pronunciations.txt"].map { model.appending(path: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        let entries = try paths.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        let tokens = model.appending(path: "tokens.txt")
        let table = try String(contentsOf: tokens, encoding: .utf8)
        let kokoro = sherpaOnnxOfflineTtsKokoroModelConfig(
            model: model.appending(path: "model.onnx").path,
            voices: model.appending(path: "voices.bin").path,
            tokens: tokens.path,
            lexicon: paths.map(\.path).joined(separator: ",")
        )
        let config = sherpaOnnxOfflineTtsModelConfig(kokoro: kokoro, numThreads: 2)
        var tts = sherpaOnnxOfflineTtsConfig(model: config)
        let loaded = SherpaOnnxOfflineTtsWrapper(config: &tts)
        guard loaded.tts != nil else { throw KokoroError.modelNotInstalled }
        engine = loaded
        lexicon = KokoroLexicon(entries)
        symbols = Set(table.split(whereSeparator: \.isNewline).compactMap {
            $0.split(whereSeparator: \.isWhitespace).first.map(String.init)
        }).union([" "])
    }

    private func unload() {
        engine = nil
        lexicon = KokoroLexicon()
        symbols.removeAll()
        g2p.unload()
    }
}

// MARK: - KokoroError

private enum KokoroError: Error {
    case modelNotInstalled, invalidAudio, missingPronunciation(String)
}

// MARK: - SpeechText

private enum SpeechText {
    static func expanded(_ text: String) -> String {
        let pattern = #"(?<![\p{L}\d])(?:\$\d[\d,]*(?:\.\d{1,2})?|\d[\d,]*(?:\.\d+)?%?)(?![\p{L}\d])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let mutable = NSMutableString(string: text)
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: text) else { continue }
            let raw = String(text[range])
            let values = raw.filter { $0 != "," && $0 != "%" && $0 != "$" }
            guard let number = Decimal(string: values, locale: Locale(identifier: "en_US_POSIX")) else { continue }
            let formatter = NumberFormatter()
            formatter.locale = Locale(identifier: "en_US")
            formatter.numberStyle = .spellOut
            guard let value = formatter.string(from: NSDecimalNumber(decimal: number)) else { continue }
            let suffix = raw
                .hasSuffix("%") ? " percent" : (raw.hasPrefix("$") ? (number == 1 ? " dollar" : " dollars") : "")
            mutable.replaceCharacters(in: match.range, with: value + suffix)
        }
        return mutable as String
    }
}

// MARK: - KokoroLexicon

private struct KokoroLexicon {
    // MARK: Lifecycle

    init(_ contents: String = "") {
        var entries: [String: Substring] = [:]
        for line in contents.split(whereSeparator: \.isNewline) {
            let fields = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            if fields.count == 2 { entries[fields[0].lowercased()] = fields[1] }
        }
        self.entries = entries
    }

    // MARK: Internal

    func contains(_ word: String) -> Bool { entries[word] != nil }

    func tokens(for text: String, fallback: (String) throws -> [String]? = { _ in nil }) throws -> [String] {
        var tokens: [String] = []
        for match in text.matches(of: Self.parts) {
            let part = match.output
            if part.first?.isLetter == true || part.first?.isNumber == true {
                guard let phones = try resolve(String(part), fallback: fallback), !phones.isEmpty else {
                    throw KokoroError.missingPronunciation(String(part))
                }
                if !tokens.isEmpty { tokens.append(" ") }
                tokens.append(contentsOf: phones)
            } else {
                tokens.append(String(part))
            }
        }
        return tokens
    }

    func pronunciation(of word: String) -> [String]? {
        if Self.initialisms.contains(word), let letters = spellLetters(word) { return letters }
        let original = word
        let word = word.lowercased()
        if let exact = lookup([word]) { return exact }
        if original.count > 1, original.count <= 5,
           original.utf8.allSatisfy({ (65 ... 90).contains($0) }),
           let letters = spellLetters(original) { return letters }
        if word.contains("-") {
            let parts = original.split(separator: "-").map { pronunciation(of: String($0)) }
            if parts.allSatisfy({ $0 != nil }) { return Array(parts.compactMap { $0 }.joined(separator: [" "])) }
        }
        if word.hasSuffix("'s"), let stem = lookup([String(word.dropLast(2))]) {
            return plural(of: stem)
        }
        if word.hasSuffix("s") {
            var stems = [String(word.dropLast())]
            if word.hasSuffix("ies") { stems.append(String(word.dropLast(3)) + "y") }
            if word.hasSuffix("es") { stems.append(String(word.dropLast(2))) }
            if let stem = lookup(stems) { return plural(of: stem) }
        }
        if word.hasSuffix("ed") {
            let base = String(word.dropLast(2))
            var stems = [String(word.dropLast()), base, undoubled(base)]
            if word.hasSuffix("ied") { stems.insert(String(word.dropLast(3)) + "y", at: 0) }
            if let stem = lookup(stems), let last = stem.last {
                if ["t", "d", "ɾ"].contains(last) { return stem + ["ɪ", "d"] }
                return stem + [isVoiceless(last) ? "t" : "d"]
            }
        }
        if word.hasSuffix("ing") {
            let base = String(word.dropLast(3))
            if let stem = lookup([base, base + "e", undoubled(base)]) {
                return stem + ["ɪ", "ŋ"]
            }
        }
        return nil
    }

    // MARK: Private

    private static let parts = #/\p{L}+(?:['-]\p{L}+)*|\p{N}+|[.,;:!?]/#
    private static let initialisms: Set<String> = [
        "AI",
        "API",
        "CPU",
        "GPU",
        "USB",
        "URL",
        "HTML",
        "CSS",
        "UI",
        "UX",
        "UK",
        "US",
        "USA",
        "FBI",
        "BBC",
        "ID",
        "PDF",
        "TV",
        "PC",
        "CEO",
        "ATM",
        "GPS",
        "DVD",
        "TTS",
        "ASR",
    ]

    private let entries: [String: Substring]

    private func resolve(_ word: String, fallback: (String) throws -> [String]?) throws -> [String]? {
        if let known = pronunciation(of: word) { return known }
        if word.contains("-") {
            var phones: [String] = []
            for part in word.split(separator: "-") {
                guard let resolved = try resolve(String(part), fallback: fallback) else { return nil }
                if !phones.isEmpty { phones.append(" ") }
                phones.append(contentsOf: resolved)
            }
            return phones.isEmpty ? nil : phones
        }
        if word.lowercased().hasSuffix("'s"), let stem = try resolve(String(word.dropLast(2)), fallback: fallback) {
            return plural(of: stem)
        }
        return try fallback(word)
    }

    private func spellLetters(_ word: String) -> [String]? {
        var phones: [String] = []
        for letter in word.lowercased() {
            let pronunciation = lookup([String(letter)])
            guard let pronunciation else { return nil }
            if !phones.isEmpty { phones.append(" ") }
            phones.append(contentsOf: pronunciation)
        }
        return phones
    }

    private func lookup(_ forms: [String]) -> [String]? {
        for form in forms {
            if let phones = entries[form] {
                return phones.split(whereSeparator: \.isWhitespace).map(String.init)
            }
        }
        return nil
    }

    private func plural(of stem: [String]) -> [String] {
        guard let last = stem.last else { return stem }
        if ["s", "z", "ʃ", "ʒ", "ʧ", "ʤ"].contains(last) { return stem + ["ɪ", "z"] }
        return stem + [isVoiceless(last) ? "s" : "z"]
    }

    private func isVoiceless(_ phone: String) -> Bool {
        ["p", "t", "k", "f", "θ", "s", "ʃ", "ʧ"].contains(phone)
    }

    private func undoubled(_ stem: String) -> String {
        stem.last == stem.dropLast().last ? String(stem.dropLast()) : stem
    }
}

// MARK: - KokoroText

private enum KokoroText {
    // MARK: Internal

    static func prepare(_ text: String) -> String {
        var text = text.precomposedStringWithCompatibilityMapping
        for mark in ["’", "‘", "ʼ"] { text = text.replacingOccurrences(of: mark, with: "'") }
        for mark in ["‐", "‑", "−"] { text = text.replacingOccurrences(of: mark, with: "-") }
        for mark in ["–", "—"] { text = text.replacingOccurrences(of: mark, with: ", ") }
        text = replace(#"(?i)\be\.g\."#, in: text) { _ in "for example" }
        text = replace(#"(?i)\bi\.e\."#, in: text) { _ in "that is" }
        let titles = ["dr": "doctor", "mr": "mister", "mrs": "missus", "ms": "miz", "prof": "professor"]
        text = replace(#"(?i)\b(dr|mr|mrs|ms|prof)\.(?=\s|$)"#, in: text) {
            titles[String($0.dropLast()).lowercased()] ?? $0
        }
        text = replace(#"\b(?:[A-Za-z]\.){2,}"#, in: text) {
            $0.filter(\.isLetter).map { String($0).uppercased() }.joined(separator: " ")
        }
        text = replace(#"\b(?:[01]?\d|2[0-3]):[0-5]\d\b"#, in: text) { time in
            let parts = time.split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2 else { return time }
            let minutes = parts[1] == 0 ? "o'clock" : (parts[1] < 10 ? "oh " : "") + spell(parts[1])
            return spell(parts[0]) + " " + minutes
        }
        text = replace(#"(?<![\p{L}\d])[$£€]\d[\d,]*(?:\.\d{1,2})?(?![\p{L}\d]|\.\d)"#, in: text) { money in
            let currency = money.first!
            let parts = money.dropFirst().replacingOccurrences(of: ",", with: "").split(separator: ".")
            guard let whole = Int(parts[0]) else { return money }
            let fraction = parts.count == 2 ? Int(parts[1].padding(toLength: 2, withPad: "0", startingAt: 0)) ?? 0 : 0
            let unit = currency == "$" ? "dollar" : (currency == "£" ? "pound" : "euro")
            let small = currency == "£" ? (fraction == 1 ? "penny" : "pence") : (fraction == 1 ? "cent" : "cents")
            var result = whole > 0 || fraction == 0 ? spell(whole) + " " + unit + (whole == 1 ? "" : "s") : ""
            if fraction > 0 { result += (result.isEmpty ? "" : " and ") + spell(fraction) + " " + small }
            return result
        }
        text = replace(#"(?i)\b\d+(?:st|nd|rd|th)\b"#, in: text) { ordinal in
            guard let number = Int(ordinal.dropLast(2)), number > 0 else { return ordinal }
            let value = spell(number)
            let endings = [
                "one": "first",
                "two": "second",
                "three": "third",
                "five": "fifth",
                "eight": "eighth",
                "nine": "ninth",
                "twelve": "twelfth",
            ]
            return replace(#"[a-z]+$"#, in: value) { last in
                endings[last] ?? (last.hasSuffix("y") ? String(last.dropLast()) + "ieth" : last + "th")
            }
        }
        text = replace(#"(?<![\p{L}\d])-(?=\d)"#, in: text) { _ in "minus " }
        for (symbol, word) in [("&", " and "), ("+", " plus "), ("@", " at ")] {
            text = text.replacingOccurrences(of: symbol, with: word)
        }
        text = SpeechText.expanded(text)
        text = replace(#"\.{2,}"#, in: text) { _ in "." }
        return replace(#"\s+"#, in: text) { _ in " " }.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Private

    private static func spell(_ number: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .spellOut
        return formatter.string(from: NSNumber(value: number)) ?? String(number)
    }

    private static func replace(_ pattern: String, in text: String, using transform: (String) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let result = NSMutableString(string: text)
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: text) else { continue }
            result.replaceCharacters(in: match.range, with: transform(String(text[range])))
        }
        return result as String
    }
}

// MARK: - KokoroG2P

/// Owned by KokoroSpeech's serial actor. The bundled US BART model only runs
/// after dictionary/rule lookup fails; it never generates or replaces the voice.
private final class KokoroG2P {
    // MARK: Lifecycle

    init(resources: URL?) {
        self.resources = resources
    }

    // MARK: Internal

    func pronunciation(of word: String) throws -> [String]? {
        try Task.checkCancellation()
        let word = word.folding(
            options: [.diacriticInsensitive, .widthInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        ).lowercased()
        // Do not feed other scripts, arbitrary symbols, or unbounded inputs to
        // this English-only model, and never accept a partially decoded word.
        guard !word.isEmpty, word.count <= 48,
              word.utf8.allSatisfy({ (97 ... 122).contains($0) || $0 == 39 || $0 == 45 }) else { return nil }
        if let known = cache[word] { return known }
        try load()
        guard let vocabulary, let encoder, let decoder else { return nil }
        var input = [vocabulary.bos_token_id]
        for letter in word {
            guard let id = vocabulary.grapheme_to_id[String(letter)] else { return nil }
            input.append(id)
        }
        input.append(vocabulary.eos_token_id)
        let encoded = try encoder
            .prediction(from: MLDictionaryFeatureProvider(dictionary: ["input_ids": try array(input)]))
        guard let hidden = encoded.featureValue(for: "encoder_hidden_states")?.multiArrayValue else { return nil }
        var ids = [vocabulary.bos_token_id]
        var phones: [String] = []
        for _ in 0 ..< 64 {
            try Task.checkCancellation()
            let length = ids.count
            let mask = try MLMultiArray(
                shape: [1, NSNumber(value: length), NSNumber(value: length)],
                dataType: .float32
            )
            for row in 0 ..< length {
                for column in 0 ..< length { mask[[0, row, column] as [NSNumber]] = column > row ? -10_000 : 0 }
            }
            let output = try decoder.prediction(from: MLDictionaryFeatureProvider(dictionary: [
                "decoder_input_ids": try array(ids), "encoder_hidden_states": hidden,
                "position_ids": try array(Array(2 ..< (length + 2))), "causal_mask": mask,
            ]))
            guard let logits = output.featureValue(for: "logits")?.multiArrayValue,
                  logits.shape.count == 3, logits.shape[1].intValue == length else { return nil }
            var best = -1
            var score = -Float.infinity
            for id in 0 ..< logits.shape[2].intValue {
                let value = logits[[0, length - 1, id] as [NSNumber]].floatValue
                guard value.isFinite else { return nil }
                if value > score { score = value; best = id }
            }
            if best == vocabulary.eos_token_id {
                guard !phones.isEmpty else { return nil }
                if cache.count >= 512 { cache.removeAll(keepingCapacity: true) }
                cache[word] = phones
                return phones
            }
            // BART emits a leading BOS once before the pronunciation tokens.
            if ids.count == 1, best == vocabulary.bos_token_id {
                ids.append(best)
                continue
            }
            guard best > 3, let phone = vocabulary.id_to_phoneme[String(best)] else { return nil }
            phones.append(phone)
            ids.append(best)
        }
        return nil
    }

    func unload() {
        encoder = nil
        decoder = nil
        vocabulary = nil
        cache.removeAll()
    }

    // MARK: Private

    private struct Vocabulary: Decodable {
        let grapheme_to_id: [String: Int]
        let id_to_phoneme: [String: String]
        let bos_token_id: Int
        let eos_token_id: Int
        let pad_token_id: Int
    }

    private let resources: URL?
    private var vocabulary: Vocabulary?
    private var encoder: MLModel?
    private var decoder: MLModel?
    private var cache: [String: [String]] = [:]

    private func array(_ values: [Int]) throws -> MLMultiArray {
        let result = try MLMultiArray(shape: [1, NSNumber(value: values.count)], dataType: .int32)
        for (index, value) in values.enumerated() { result[index] = NSNumber(value: value) }
        return result
    }

    private func load() throws {
        guard encoder == nil || decoder == nil else { return }
        guard let resources else { throw KokoroError.modelNotInstalled }
        let vocabulary = try JSONDecoder().decode(
            Vocabulary.self,
            from: Data(contentsOf: resources.appending(path: "g2p_vocab.json"))
        )
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        let encoderURL = resources.appending(path: "G2PEncoder.mlmodelc")
        let decoderURL = resources.appending(path: "G2PDecoder.mlmodelc")
        let encoder = try MLModel(contentsOf: encoderURL, configuration: configuration)
        let decoder = try MLModel(contentsOf: decoderURL, configuration: configuration)
        self.vocabulary = vocabulary
        self.encoder = encoder
        self.decoder = decoder
    }
}
