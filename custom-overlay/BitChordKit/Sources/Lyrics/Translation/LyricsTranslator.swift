import CryptoKit
import BitChordCore
import Foundation
import os

/// Lightweight, on-demand lyric translation and romanization (Android: `LyricsTranslation.kt`).
///
/// Translates the currently loaded lyric lines directly (never relying on song-title database
/// lookup), defaulting to Traditional Chinese (`zh-TW`) with memory + disk caching under Caches.
///
/// **Timing survives translation.** Every translated line keeps its `timeMs`,
/// `sungUntilMs`, duet side, background placement, instrumental gaps and list position.
/// Source-language word boundaries cannot describe a translated sentence, so a word-synced
/// line gets one word spanning the original vocal and a `timingSource` pointing at the
/// original: `revealedChars` then projects the original's non-uniform character progress
/// onto the new text, so the sweep follows the source's holds, pauses and pace changes.
public final class LyricsTranslator: Sendable {
    public enum TranslationResult: Hashable, Sendable {
        case translated(lines: [LyricLine], sourceLanguage: String, fromCache: Bool)
        /// The detected source language is the target language: nothing to translate.
        case sameLanguage(String)
        /// Network failure, a malformed or partial answer, or nothing to translate.
        case unavailable
    }

    public enum RomanizationResult: Hashable, Sendable {
        case romanized(lines: [LyricLine], sourceLanguage: String, fromCache: Bool)
        /// Every letter is already Latin.
        case alreadyRomanized
        case unavailable
    }

    /// A shared translator caching under the app's Caches directory.
    public static let shared = LyricsTranslator()

    static let endpoint = URL(string: "https://translate.googleapis.com/translate_a/single")!
    static let inputToolsEndpoint = URL(string: "https://inputtools.google.com/request")!
    /// Version 4 replaces the PUA separator (which Google's `zh -> zh-Hant` transducer corrupted
    /// from `\u{E001}` into `\u{E000}`) with an ASCII numeric tag delimiter and resilient fallback.
    static let cacheVersion = 4
    static let maxCacheBytes = 2 * 1024 * 1024
    static let maxBatchChars = 1_800
    static let maxBatchLines = 25
    static let maxParallelRequests = 2
    /// Requests have a 12-second call deadline.
    static let deadline: TimeInterval = 12
    private static let browserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    private static let legacyAgent = "BitChord/1.5.2"

    /// Tolerant split pattern for `[[[0001]]]` numeric slot delimiters (handles optional whitespace
    /// or full-width brackets if an upstream model normalizes punctuation).
    private static let markerRegex = LyricsRegex(
        #"(?:\r?\n)?\s*[\[【]{2,3}\s*[0-9０-９]+\s*[\]】]{2,3}\s*(?:\r?\n)?"#,
        fallback: #"\[\[\[[0-9]+\]\]\]"#
    )
    /// Also strips any stray leading/trailing marker fragments if a line came back with one.
    private static let strayMarkerRegex = LyricsRegex(
        #"[\[【]{2,3}\s*[0-9０-９]+\s*[\]】]{2,3}"#,
        fallback: #"\[\[\[[0-9]+\]\]\]"#
    )

    private let http: LyricsHTTP
    private let memory = LyricsTranslationMemory(capacity: 24)
    private let disk: LyricsTranslationDiskCache?

    /// - Parameters:
    ///   - session: used for every request.
    ///   - cacheDirectory: where translations are persisted; `Caches/lyrics_translation_v4`
    ///     by default. Pass nil to keep the cache in memory only.
    public init(session: URLSession = BitChordHTTP.session, cacheDirectory: URL? = LyricsTranslator.defaultCacheDirectory) {
        http = LyricsHTTP(session: session)
        disk = cacheDirectory.map(LyricsTranslationDiskCache.init(directory:))
    }

    public static var defaultCacheDirectory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("lyrics_translation_v4", isDirectory: true)
    }

    // MARK: Translation

    /// `lines` translated into `targetLanguage` (a Google code such as `zh-TW`, `en`).
    ///
    /// The tag is sent as given rather than reduced to a base language: `zh-CN` and `zh-TW` are
    /// the same language in two scripts, and canonicalising either to `"zh"` hands back
    /// Simplified whichever was asked for.
    public func translate(trackId: String, lines: [LyricLine], targetLanguage: String) async -> TranslationResult {
        let target = Self.normalizedTarget(targetLanguage)
        if target.kIsBlank || lines.isEmpty { return .unavailable }
        let slots = Self.flatten(lines)
        if slots.isEmpty { return .unavailable }

        // Skip redundant network requests when the lyrics are already predominantly Chinese
        // and the target is Traditional Chinese (avoids duplicate Chinese-under-Chinese lines).
        if Self.isTraditionalChineseTarget(target), Self.isPredominantlyChinese(slots) {
            return .sameLanguage("zh-TW")
        }

        let key = Self.cacheKey(trackId: trackId, target: target, slots: slots)
        if let cached = await cached(key), cached.version == Self.cacheVersion, cached.texts.count == slots.count {
            if Self.sameLanguage(cached.sourceLanguage, target) { return .sameLanguage(cached.sourceLanguage) }
            let normalized = Self.isTraditionalChineseTarget(target)
                ? cached.texts.map(Self.toTraditionalChinese)
                : cached.texts
            return .translated(lines: Self.rebuild(lines, slots: slots, translated: normalized), sourceLanguage: cached.sourceLanguage, fromCache: true)
        }

        let batches = Self.batches(slots)
        guard let answers = await answers(for: batches, { try await self.translateBatchResilient($0, target: target) }) else {
            return .unavailable
        }
        let source = Self.dominantLanguage(answers)
        if source.kIsBlank { return .unavailable }

        var translated = answers.flatMap(\.translations)
        if translated.count != slots.count { return .unavailable }

        // Google's auto-detection understands many Latin-script Hindi/Urdu/Punjabi lyrics,
        // but its NMT occasionally returns whole phrases unchanged ("tera hone laga hoon").
        if !Self.sameLanguage(source, target),
           Self.predominantlyLatin(slots),
           Self.unchangedWeight(slots, translated) * 3 >= slots.reduce(0, { $0 + $1.text.kLength }),
           let retried = await retryRomanizedTranslation(batches, sourceLanguage: source, target: target),
           retried.count == slots.count,
           Self.unchangedWeight(slots, retried) < Self.unchangedWeight(slots, translated) {
            translated = retried
        }

        if Self.isTraditionalChineseTarget(target) {
            translated = translated.map(Self.toTraditionalChinese)
        }

        let entry = CachedTranslation(version: Self.cacheVersion, sourceLanguage: source, targetLanguage: target, texts: translated)
        await store(entry, key: key)
        if Self.sameLanguage(source, target) { return .sameLanguage(source) }
        return .translated(lines: Self.rebuild(lines, slots: slots, translated: translated), sourceLanguage: source, fromCache: false)
    }

    // MARK: Romanization

    /// `lines` in Latin script ("Shizuka na minato ni…"), with the same timing guarantees as
    /// `translate`.
    public func romanize(trackId: String, lines: [LyricLine], targetLanguage: String) async -> RomanizationResult {
        if lines.isEmpty { return .unavailable }
        let slots = Self.flatten(lines)
        if slots.isEmpty { return .unavailable }
        if !Self.hasNonLatinLetters(slots) { return .alreadyRomanized }

        let key = Self.cacheKey(trackId: trackId, target: "romanize", slots: slots)
        if let cached = await cached(key), cached.version == Self.cacheVersion, cached.texts.count == slots.count {
            return .romanized(lines: Self.rebuild(lines, slots: slots, translated: cached.texts), sourceLanguage: cached.sourceLanguage, fromCache: true)
        }

        let target = targetLanguage.kTrimmed.kIfBlank("en")
        guard let answers = await answers(for: Self.batches(slots), { try await self.requestRomanizationBatch($0, target: target) }) else {
            return .unavailable
        }
        let source = Self.dominantLanguage(answers)
        let romanized = answers.flatMap(\.translations)
        if source.kIsBlank || romanized.count != slots.count { return .unavailable }
        if Self.unchangedWeight(slots, romanized) == slots.reduce(0, { $0 + $1.text.kLength }) {
            return .unavailable
        }

        await store(CachedTranslation(version: Self.cacheVersion, sourceLanguage: source, targetLanguage: "Latn", texts: romanized), key: key)
        return .romanized(lines: Self.rebuild(lines, slots: slots, translated: romanized), sourceLanguage: source, fromCache: false)
    }

    // MARK: Slots and batches

    struct TextSlot: Hashable {
        let lineIndex: Int
        let background: Bool
        let text: String
        let sectionHeader: Bool
    }

    struct Batch: Hashable {
        let slots: [TextSlot]
        let payload: String
    }

    struct BatchAnswer: Hashable {
        let translations: [String]
        let sourceLanguage: String
        let sourceWeight: Int
    }

    /// Every non-blank lead and background text, in order. Blank instrumental lines are
    /// preserved and never sent; section labels ("[Chorus]") go without their brackets.
    static func flatten(_ lines: [LyricLine]) -> [TextSlot] {
        var slots = [TextSlot]()
        for (index, line) in lines.enumerated() {
            if !line.text.kIsBlank {
                let header = GeniusProvider.isSectionHeader(line.text)
                let text = header ? line.text.kRemovingPrefix("[").kRemovingSuffix("]").kTrimmed : line.text
                slots.append(TextSlot(lineIndex: index, background: false, text: text, sectionHeader: header))
            }
            if let background = line.background, !background.text.kIsBlank {
                slots.append(TextSlot(lineIndex: index, background: true, text: background.text, sectionHeader: false))
            }
        }
        return slots
    }

    /// Slots batched up to `maxBatchChars` and `maxBatchLines`, separated by ASCII numeric
    /// markers (`[[[0001]]]`) that survive Google's `zh -> zh-Hant` conversion intact.
    static func batches(_ slots: [TextSlot]) -> [Batch] {
        var result = [Batch]()
        var current = [TextSlot]()
        var length = 0
        func flush() {
            if current.isEmpty { return }
            result.append(Batch(slots: current, payload: payload(current)))
            current = []
            length = 0
        }
        for slot in slots {
            let added = slot.text.kLength + (current.isEmpty ? 0 : 12)
            if !current.isEmpty && (length + added > maxBatchChars || current.count >= maxBatchLines) {
                flush()
            }
            current.append(slot)
            length += added
        }
        flush()
        return result
    }

    private static func payload(_ slots: [TextSlot]) -> String {
        var out = ""
        for (index, slot) in slots.enumerated() {
            if index > 0 { out += "\n" + marker(index) + "\n" }
            out += singleLine(slot.text)
        }
        return out
    }

    private static func newlinePayload(_ slots: [TextSlot]) -> String {
        slots.map { singleLine($0.text) }.joined(separator: "\n")
    }

    private static func singleLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .kTrimmed
    }

    private static func marker(_ index: Int) -> String {
        let digits = String(index)
        let padded = String(repeating: "0", count: max(0, 4 - digits.count)) + digits
        return "[[[" + padded + "]]]"
    }

    /// Batches answered at most `maxParallelRequests` at a time. Nil if any batch failed.
    private func answers(for batches: [Batch], _ request: @escaping @Sendable (Batch) async throws -> BatchAnswer?) async -> [BatchAnswer]? {
        var all = [BatchAnswer]()
        var start = 0
        while start < batches.count {
            let group = Array(batches[start..<min(start + Self.maxParallelRequests, batches.count)])
            let answered = await withTaskGroup(of: (Int, BatchAnswer?).self) { tasks in
                for (index, batch) in group.enumerated() {
                    tasks.addTask { (index, try? await request(batch)) }
                }
                var collected = [BatchAnswer?](repeating: nil, count: group.count)
                for await (index, answer) in tasks { collected[index] = answer }
                return collected
            }
            if Task.isCancelled { return nil }
            for answer in answered {
                guard let answer else { return nil }
                all.append(answer)
            }
            start += Self.maxParallelRequests
        }
        return all
    }

    /// The source language by weight of text, grouping on the canonical language.
    private static func dominantLanguage(_ answers: [BatchAnswer]) -> String {
        var order = [String]()
        var weights = [String: Int]()
        for answer in answers {
            let language = canonicalLanguage(answer.sourceLanguage)
            if weights[language] == nil { order.append(language) }
            weights[language, default: 0] += answer.sourceWeight
        }
        return order.kMaxBy { weights[$0] ?? 0 } ?? ""
    }

    // MARK: Resilient requests

    /// Translates a batch with multi-tier fallback:
    /// 1. `client=gtx` with `[[[index]]]` numeric markers.
    /// 2. `client=dict-chrome-ex` with `[[[index]]]` numeric markers.
    /// 3. `client=gtx` with plain newline separation.
    /// 4. Recursive half-split if a single batch still fails line-count alignment.
    private func translateBatchResilient(
        _ batch: Batch,
        target: String,
        sourceLanguage: String = "auto",
        depth: Int = 0
    ) async throws -> BatchAnswer? {
        if let gtx = try? await requestBatch(batch, target: target, sourceLanguage: sourceLanguage, client: "gtx") {
            return gtx
        }
        if let chrome = try? await requestBatch(batch, target: target, sourceLanguage: sourceLanguage, client: "dict-chrome-ex") {
            return chrome
        }
        if batch.slots.count > 1,
           let byNewline = try? await requestBatchByNewline(batch, target: target, sourceLanguage: sourceLanguage) {
            return byNewline
        }
        // Last resort: bisect the batch so one unusual line cannot drop the whole song.
        if batch.slots.count >= 4, depth < 3 {
            let mid = batch.slots.count / 2
            let leftSlots = Array(batch.slots[..<mid])
            let rightSlots = Array(batch.slots[mid...])
            let leftBatch = Batch(slots: leftSlots, payload: Self.payload(leftSlots))
            let rightBatch = Batch(slots: rightSlots, payload: Self.payload(rightSlots))
            if let left = try? await translateBatchResilient(leftBatch, target: target, sourceLanguage: sourceLanguage, depth: depth + 1),
               let right = try? await translateBatchResilient(rightBatch, target: target, sourceLanguage: sourceLanguage, depth: depth + 1) {
                let source = left.sourceWeight >= right.sourceWeight ? left.sourceLanguage : right.sourceLanguage
                return BatchAnswer(
                    translations: left.translations + right.translations,
                    sourceLanguage: source,
                    sourceWeight: left.sourceWeight + right.sourceWeight
                )
            }
        }
        return nil
    }

    private func requestBatch(
        _ batch: Batch,
        target: String,
        sourceLanguage: String = "auto",
        client: String = "gtx"
    ) async throws -> BatchAnswer? {
        let agent = client == "gtx" ? Self.browserAgent : Self.legacyAgent
        let body = try await http.postForm(
            Self.endpoint,
            form: [("client", client), ("sl", sourceLanguage), ("tl", target), ("dt", "t"), ("q", batch.payload)],
            headers: ["User-Agent": agent, "Accept": "application/json"],
            deadline: Self.deadline
        )
        return Self.parseTranslation(body, batch: batch)
    }

    private func requestBatchByNewline(
        _ batch: Batch,
        target: String,
        sourceLanguage: String = "auto"
    ) async throws -> BatchAnswer? {
        let joined = Self.newlinePayload(batch.slots)
        let body = try await http.postForm(
            Self.endpoint,
            form: [("client", "gtx"), ("sl", sourceLanguage), ("tl", target), ("dt", "t"), ("q", joined)],
            headers: ["User-Agent": Self.browserAgent, "Accept": "application/json"],
            deadline: Self.deadline
        )
        guard let root = LyricsJSON.parse(body)?.array, let segments = root.first?.array else { return nil }
        var translated = ""
        for segment in segments {
            guard let parts = segment.array else { return nil }
            translated += parts.first?.content ?? ""
        }
        let source = root.kGet(2)?.content ?? ""
        let lines = translated
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map(\.kTrimmed)
        let nonEmpty = lines.count == batch.slots.count ? lines : lines.filter { !$0.isEmpty }
        guard nonEmpty.count == batch.slots.count else { return nil }
        let cleaned = zip(batch.slots, nonEmpty).map { slot, text in
            text.kIsBlank ? slot.text : text
        }
        return BatchAnswer(translations: cleaned, sourceLanguage: source.kIfBlank("und"), sourceWeight: joined.kLength)
    }

    static func parseTranslation(_ body: String, batch: Batch) -> BatchAnswer? {
        guard let root = LyricsJSON.parse(body)?.array, let segments = root.first?.array else { return nil }
        var translated = ""
        for segment in segments {
            guard let parts = segment.array else { return nil }
            translated += parts.first?.content ?? ""
        }
        let source = root.kGet(2)?.content ?? ""
        if batch.slots.count == 1 {
            let single = strayMarkerRegex.replacing(in: translated, with: "").kTrimmed
            let final = single.kIsBlank ? batch.slots[0].text : single
            return BatchAnswer(translations: [final], sourceLanguage: source.kIfBlank("und"), sourceWeight: batch.payload.kLength)
        }
        let parts = markerRegex.split(translated).map {
            strayMarkerRegex.replacing(in: $0, with: "").kTrimmed
        }
        guard parts.count == batch.slots.count else { return nil }
        // Preserve original slot text for any blank/symbolic line instead of dropping the whole song.
        let cleaned = zip(batch.slots, parts).map { slot, text in
            text.kIsBlank ? slot.text : text
        }
        return BatchAnswer(translations: cleaned, sourceLanguage: source.kIfBlank("und"), sourceWeight: batch.payload.kLength)
    }

    private func requestRomanizationBatch(_ batch: Batch, target: String) async throws -> BatchAnswer? {
        let body = try await http.postForm(
            Self.endpoint,
            form: [("client", "gtx"), ("sl", "auto"), ("tl", target), ("dt", "rm"), ("q", batch.payload)],
            headers: ["User-Agent": Self.browserAgent, "Accept": "application/json"],
            deadline: Self.deadline
        )
        return Self.parseRomanization(body, batch: batch)
    }

    static func parseRomanization(_ body: String, batch: Batch) -> BatchAnswer? {
        guard let root = LyricsJSON.parse(body)?.array, let segments = root.first?.array else { return nil }
        var romanized = ""
        for segment in segments {
            guard let parts = segment.array else { return nil }
            romanized += parts.kGet(3)?.content ?? ""
        }
        let source = root.kGet(2)?.content ?? ""
        let parts = markerRegex.split(romanized).map {
            strayMarkerRegex.replacing(in: $0, with: "").kTrimmed
        }
        if source.kIsBlank || parts.count != batch.slots.count || parts.contains(where: \.kIsBlank) { return nil }
        return BatchAnswer(translations: parts, sourceLanguage: source, sourceWeight: batch.payload.kLength)
    }

    private func retryRomanizedTranslation(_ batches: [Batch], sourceLanguage: String, target: String) async -> [String]? {
        let source = Self.canonicalLanguage(sourceLanguage)
        if source.kIsBlank || source == "en" { return nil }
        let answers = await answers(for: batches) { batch in
            guard let native = try await self.requestNativeScript(batch.payload, sourceLanguage: source) else { return nil }
            return try await self.translateBatchResilient(Batch(slots: batch.slots, payload: native), target: target, sourceLanguage: source)
        }
        return answers?.flatMap(\.translations)
    }

    private func requestNativeScript(_ text: String, sourceLanguage: String) async throws -> String? {
        let body = try await http.postForm(
            Self.inputToolsEndpoint,
            form: [
                ("text", text), ("itc", sourceLanguage + "-t-i0-und"), ("num", "1"), ("cp", "0"), ("cs", "1"),
                ("ie", "utf-8"), ("oe", "utf-8"),
            ],
            headers: ["User-Agent": Self.legacyAgent, "Accept": "application/json"],
            deadline: Self.deadline
        )
        return Self.parseInputTools(body)
    }

    static func parseInputTools(_ body: String) -> String? {
        guard let root = LyricsJSON.parse(body)?.array, root.first?.content == "SUCCESS",
              let native = root.kGet(1)?.array?.first?.array?.kGet(1)?.array?.first?.content,
              !native.kIsBlank
        else { return nil }
        return native
    }

    // MARK: Script and language

    private static let latinLetter = LyricsRegex(#"[\p{L}&&\p{Script=Latin}]"#, fallback: "[A-Za-z]")
    private static let otherLetter = LyricsRegex(#"[\p{L}&&[^\p{Script=Latin}]]"#, fallback: "[^A-Za-z0-9\\s\\p{P}]")
    private static let whitespaceCollapse = LyricsRegex(#"[ \t\n\x0B\f\r]+"#, fallback: "\\s+")

    static func normalizedTarget(_ tag: String) -> String {
        let trimmed = tag.kTrimmed
        let lower = trimmed.lowercased()
        if lower == "zh-hant" || lower == "zh_hant" || lower == "zh_tw" || lower == "zh-hant-tw" {
            return "zh-TW"
        }
        return trimmed
    }

    static func isTraditionalChineseTarget(_ tag: String) -> Bool {
        let lower = tag.lowercased()
        return lower == "zh-tw" || lower == "zh-hk" || lower == "zh-mo" || lower.contains("hant")
    }

    /// Returns true when the lyric sheet is already predominantly Chinese (with negligible
    /// Japanese Kana or Korean Hangul) so Chinese songs skip redundant translation.
    static func isPredominantlyChinese(_ slots: [TextSlot]) -> Bool {
        var han = 0
        var kanaOrHangul = 0
        var totalLetters = 0
        for slot in slots {
            for scalar in slot.text.unicodeScalars {
                let v = scalar.value
                if (0x3040...0x30FF).contains(v) || (0x31F0...0x31FF).contains(v)
                    || (0xAC00...0xD7AF).contains(v) || (0x1100...0x11FF).contains(v) {
                    kanaOrHangul += 1
                    totalLetters += 1
                } else if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) || (0xF900...0xFAFF).contains(v) {
                    han += 1
                    totalLetters += 1
                } else if CharacterSet.letters.contains(scalar) {
                    totalLetters += 1
                }
            }
        }
        guard totalLetters > 0, han >= 6 else { return false }
        if kanaOrHangul * 20 >= totalLetters { return false }
        return han * 100 >= totalLetters * 55
    }

    static func toTraditionalChinese(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, "Hans-Hant" as CFString, false)
        return mutable as String
    }

    static func predominantlyLatin(_ slots: [TextSlot]) -> Bool {
        var latin = 0
        var other = 0
        for slot in slots {
            latin += latinLetter.count(in: slot.text)
            other += otherLetter.count(in: slot.text)
        }
        return latin > 0 && latin >= other * 4
    }

    static func hasNonLatinLetters(_ slots: [TextSlot]) -> Bool {
        slots.contains { otherLetter.containsMatch(in: $0.text) }
    }

    static func unchangedWeight(_ slots: [TextSlot], _ transformed: [String]) -> Int {
        zip(slots, transformed).reduce(0) { total, pair in
            comparable(pair.0.text) == comparable(pair.1) ? total + pair.0.text.kLength : total
        }
    }

    private static func comparable(_ text: String) -> String {
        whitespaceCollapse.replacing(in: text.kTrimmed.lowercased(), with: " ")
    }

    /// The base language of a tag, lowercased, with Java's legacy aliases folded
    /// (`iw`→`he`, `in`→`id`, `ji`→`yi`). Empty for something that is not a language tag.
    static func canonicalLanguage(_ tag: String) -> String {
        let base = String(tag.replacingOccurrences(of: "_", with: "-").split(separator: "-", omittingEmptySubsequences: false).first ?? "")
        let lower = base.lowercased()
        let isLanguage = (2...3).contains(lower.count) || (5...8).contains(lower.count)
        guard isLanguage, lower.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) }) else { return "" }
        switch lower {
        case "iw": return "he"
        case "in": return "id"
        case "ji": return "yi"
        default: return lower
        }
    }

    static func sameLanguage(_ first: String, _ second: String) -> Bool {
        canonicalLanguage(first) == canonicalLanguage(second)
    }

    // MARK: Rebuilding

    /// The original lines with the translated text dropped in — timing untouched. An
    /// unmapped slot keeps its original text.
    static func rebuild(_ original: [LyricLine], slots: [TextSlot], translated: [String]) -> [LyricLine] {
        var byLine = [Int: [(TextSlot, String)]]()
        for (slot, text) in zip(slots, translated) { byLine[slot.lineIndex, default: []].append((slot, text)) }
        return original.enumerated().map { index, line in
            let entries = byLine[index] ?? []
            let lead = entries.first { !$0.0.background }
            let backing = entries.first { $0.0.background }
            let leadText = lead.map { $0.0.sectionHeader ? "[" + $0.1 + "]" : $0.1 } ?? line.text
            var rebuilt = line
            rebuilt.text = leadText
            rebuilt.words = retimeWords(line, leadText)
            rebuilt.timingSource = line.isWordSynced ? line : nil
            if let source = line.background {
                var background = source
                let text = backing?.1 ?? source.text
                background.text = text
                background.words = retimeWords(source, text)
                background.timingSource = source.isWordSynced ? source : nil
                rebuilt.background = background
            }
            return rebuilt
        }
    }

    /// Keep the source vocal bounds without inventing translated word timings.
    private static func retimeWords(_ source: LyricLine, _ translated: String) -> [LyricWord] {
        guard let first = source.words.first, let last = source.words.last, !translated.isEmpty else { return [] }
        return [LyricWord(startMs: first.startMs, endMs: last.endMs, text: translated)]
    }

    // MARK: Cache

    struct CachedTranslation: Codable, Hashable, Sendable {
        var version: Int
        var sourceLanguage: String
        var targetLanguage: String
        var texts: [String]
    }

    /// SHA-256 of track, destination and source text.
    static func cacheKey(trackId: String, target: String, slots: [TextSlot]) -> String {
        var source = trackId + "\u{0}" + target
        for slot in slots { source += "\u{0}" + slot.text }
        return SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func cached(_ key: String) async -> CachedTranslation? {
        if let hit = memory[key] { return hit }
        guard let fromDisk = await disk?.read(key) else { return nil }
        memory[key] = fromDisk
        return fromDisk
    }

    private func store(_ entry: CachedTranslation, key: String) async {
        memory[key] = entry
        await disk?.write(entry, key: key)
    }
}

/// The most recent translations, least-recently-used out first.
final class LyricsTranslationMemory: Sendable {
    private struct State {
        var order: [String] = []
        var values: [String: LyricsTranslator.CachedTranslation] = [:]
    }

    private let capacity: Int
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(capacity: Int) { self.capacity = capacity }

    subscript(key: String) -> LyricsTranslator.CachedTranslation? {
        get {
            state.withLock { state in
                guard let value = state.values[key] else { return nil }
                state.order.removeAll { $0 == key }
                state.order.append(key)
                return value
            }
        }
        set {
            let capacity = capacity
            state.withLock { state in
                state.order.removeAll { $0 == key }
                state.values[key] = newValue
                guard newValue != nil else { return }
                state.order.append(key)
                while state.order.count > capacity { state.values[state.order.removeFirst()] = nil }
            }
        }
    }
}

/// Compressed JSON files under a caches directory, trimmed least-recently-used first to
/// `maxCacheBytes`.
actor LyricsTranslationDiskCache {
    private let directory: URL

    init(directory: URL) { self.directory = directory }

    private func file(_ key: String) -> URL { directory.appendingPathComponent(key + ".json.deflate") }

    func read(_ key: String) -> LyricsTranslator.CachedTranslation? {
        let url = file(key)
        guard let compressed = try? Data(contentsOf: url),
              let json = try? (compressed as NSData).decompressed(using: .zlib) as Data,
              let value = try? JSONDecoder().decode(LyricsTranslator.CachedTranslation.self, from: json),
              value.version == LyricsTranslator.cacheVersion
        else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return value
    }

    func write(_ value: LyricsTranslator.CachedTranslation, key: String) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let json = try JSONEncoder().encode(value)
            let compressed = try (json as NSData).compressed(using: .zlib) as Data
            try compressed.write(to: file(key), options: .atomic)
            trim()
        } catch {
            lyricsLog.debug("Could not cache a lyrics translation: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func trim() {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
        let entries = files.filter { $0.pathExtension == "deflate" }.map { url -> (URL, Date, Int) in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return (url, values?.contentModificationDate ?? .distantPast, values?.fileSize ?? 0)
        }.sorted { $0.1 > $1.1 }
        var kept = 0
        for (url, _, size) in entries {
            kept += size
            if kept > LyricsTranslator.maxCacheBytes { try? FileManager.default.removeItem(at: url) }
        }
    }
}
