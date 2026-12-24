import CryptoKit
import BitChordCore
import Foundation
import os

/// Three-tier on-demand lyric translation and romanization engine:
/// 1. **Cache** (memory LRU + compressed disk under `Caches/lyrics_translation_v5`, keyed by
///    `trackId + target + lines SHA-256`).
/// 2. **NetEase Cloud Music human translation (`tlyric`)** with aggressive title cleanup
///    (Live/Tour/Remix/feat./Remastered stripping), strict ~2.2 s timeout budget, offset-compensated
///    timestamp + normalized-text alignment, and Simplified-to-Traditional Chinese (`Hans-Hant`).
/// 3. **Whole-song context-aware machine translation fallback** (full song joined with newlines /
///    numbered lines so cross-line grammar stays natural, with marker & bisection fallbacks).
///
/// **Timing survives translation.** Every translated line keeps its `timeMs`,
/// `sungUntilMs`, duet side, background placement, instrumental gaps and list position.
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
    /// Version 6 upgrades translation cache for whole-song LLM context translation (`LLMLyricsClient`).
    static let cacheVersion = 6
    static let maxCacheBytes = 10 * 1024 * 1024
    /// Generous batch ceiling so a typical whole song goes in a single context-preserving request.
    static let maxBatchChars = 3_200
    static let maxBatchLines = 60
    static let maxParallelRequests = 2
    /// Requests have a 12-second call deadline.
    static let deadline: TimeInterval = 12
    private static let browserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    private static let legacyAgent = "BitChord/1.5.2"

    /// Tolerant split pattern for `[[[0001]]]` numeric slot delimiters.
    private static let markerRegex = LyricsRegex(
        #"(?:\r?\n)?\s*[\[【]{2,3}\s*[0-9０-９]+\s*[\]】]{2,3}\s*(?:\r?\n)?"#,
        fallback: #"\[\[\[[0-9]+\]\]\]"#
    )
    private static let strayMarkerRegex = LyricsRegex(
        #"[\[【]{2,3}\s*[0-9０-９]+\s*[\]】]{2,3}"#,
        fallback: #"\[\[\[[0-9]+\]\]\]"#
    )
    /// Matches `[1] ...` / `【01】 ...` prefixes used by numbered-line context fallback.
    private static let numberedLinePrefix = LyricsRegex(
        #"^\s*[\[【]\s*0*([0-9０-９]+)\s*[\]】]\s*(.*)$"#,
        fallback: #"^\s*\[0*([0-9]+)\]\s*(.*)$"#
    )

    private let http: LyricsHTTP
    private let netease: NetEaseTranslationFetcher
    private let memory = LyricsTranslationMemory(capacity: 24)
    private let disk: LyricsTranslationDiskCache?
    /// Shares in-flight LLM translations between background pre-translation and foreground manual
    /// taps keyed by `cacheKey`, preventing duplicate API calls while still cancelling cleanly if
    /// all waiters cancel (e.g. rapid track skip).
    private let inFlightLLM = InFlightLLMTranslationCoalescer()

    /// - Parameters:
    ///   - session: used for every request.
    ///   - cacheDirectory: where translations are persisted; `Caches/lyrics_translation_v5`
    ///     by default. Pass nil to keep the cache in memory only.
    public init(session: URLSession = BitChordHTTP.session, cacheDirectory: URL? = LyricsTranslator.defaultCacheDirectory) {
        let client = LyricsHTTP(session: session)
        http = client
        netease = NetEaseTranslationFetcher(http: client)
        disk = cacheDirectory.map(LyricsTranslationDiskCache.init(directory:))
    }

    public static var defaultCacheDirectory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("lyrics_translation_v6", isDirectory: true)
    }

    /// Clears all in-memory and on-disk lyric translation caches (including legacy v4/v5 folders).
    public func clearCache() async {
        memory.removeAll()
        await disk?.clearAll()
        if let cachesRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            for legacy in ["lyrics_translation_v5", "lyrics_translation_v4"] {
                let legacyDir = cachesRoot.appendingPathComponent(legacy, isDirectory: true)
                try? FileManager.default.removeItem(at: legacyDir)
            }
        }
    }

    // MARK: Translation (3-Tier Pipeline)

    /// Backwards-compatible entry point (without track metadata).
    public func translate(trackId: String, lines: [LyricLine], targetLanguage: String) async -> TranslationResult {
        await translateWithSource(trackId: trackId, lines: lines, targetLanguage: targetLanguage, metadata: nil).result
    }

    /// Runs the full 3-tier translation pipeline completely off the Main Thread:
    /// 1. Local memory + disk cache (keyed by `trackId + target + lyrics SHA-256`).
    /// 2. Whole-song LLM context-aware translation (Gemini / OpenAI-compatible) whenever an API key
    ///    is configured, using strict line-index JSON mapping so timestamps never drift.
    /// 3. Existing machine translation fallback when no key is set or the LLM API fails.
    public func translateWithSource(
        trackId: String,
        lines: [LyricLine],
        targetLanguage: String,
        metadata: LyricsTranslationTrackMetadata? = nil
    ) async -> (result: TranslationResult, source: LyricsTranslationSource?) {
        let target = Self.normalizedTarget(targetLanguage)
        if target.kIsBlank || lines.isEmpty { return (.unavailable, nil) }
        let slots = Self.flatten(lines)
        if slots.isEmpty { return (.unavailable, nil) }

        // Pre-check: skip redundant API calls whenever the song is already predominantly Chinese
        // (both Traditional and Simplified Chinese) and the target is Chinese.
        let wantsTraditionalChinese = Self.isTraditionalChineseTarget(target)
        let wantsChinese = Self.isChineseTarget(target)
        if wantsChinese, Self.isPredominantlyChinese(slots) {
            Self.logSource("略過（原文已是中文，不耗 API 額度）", trackId: trackId, detail: "lines=\(slots.count)")
            return (.sameLanguage(target), nil)
        }

        let llmConfig = LLMLyricsConfigStore.shared.currentConfig()

        // Tier 1: Memory + permanent disk cache hit.
        // If LLM AI is now configured and the cached entry was an older machine fallback, upgrade
        // it via LLM so adding an API key immediately improves previously visited songs.
        let key = Self.cacheKey(trackId: trackId, target: target, slots: slots)
        if let cached = await cached(key), cached.version == Self.cacheVersion, cached.texts.count == slots.count {
            let shouldUpgradeCachedFallback = llmConfig.isConfigured && cached.origin == .machineFallback
            if !shouldUpgradeCachedFallback {
                if Self.sameLanguage(cached.sourceLanguage, target) {
                    Self.logSource("快取（同語系）", trackId: trackId, detail: "src=\(cached.sourceLanguage)")
                    return (.sameLanguage(cached.sourceLanguage), .cache)
                }
                let normalized = wantsTraditionalChinese
                    ? cached.texts.map(Self.toTraditionalChinese)
                    : cached.texts
                let originLabel = cached.origin?.logLabel ?? "未知"
                Self.logSource("快取", trackId: trackId, detail: "origin=\(originLabel), lines=\(slots.count)")
                return (
                    .translated(lines: Self.rebuild(lines, slots: slots, translated: normalized), sourceLanguage: cached.sourceLanguage, fromCache: true),
                    .cache
                )
            }
        }

        // Tier 2: Whole-song context-aware LLM translation (strict line-index JSON alignment).
        // Shares any already-running background pre-translation task for `key` (single-flight).
        if llmConfig.isConfigured {
            if let llmOutcome = await runSharedLLMTranslation(
                key: key,
                trackId: trackId,
                lines: lines,
                slots: slots,
                target: target,
                wantsTraditionalChinese: wantsTraditionalChinese,
                metadata: metadata,
                config: llmConfig,
                priority: .userInitiated,
                patchMissingWithMachine: true
            ) {
                return llmOutcome
            }
        }

        // Tier 3: Whole-song context-aware machine translation fallback.
        let batches = Self.batches(slots)
        guard let answers = await answers(for: batches, { try await self.translateBatchResilient($0, target: target) }) else {
            Self.logSource("機翻備援失敗", trackId: trackId, detail: "batches=\(batches.count)")
            return (.unavailable, nil)
        }
        let source = Self.dominantLanguage(answers)
        if source.kIsBlank { return (.unavailable, nil) }

        var translated = answers.flatMap(\.translations)
        if translated.count != slots.count { return (.unavailable, nil) }

        // Latin-script Hindi/Urdu/Punjabi retry via Input Tools.
        if !Self.sameLanguage(source, target),
           Self.predominantlyLatin(slots),
           Self.unchangedWeight(slots, translated) * 3 >= slots.reduce(0, { $0 + $1.text.kLength }),
           let retried = await retryRomanizedTranslation(batches, sourceLanguage: source, target: target),
           retried.count == slots.count,
           Self.unchangedWeight(slots, retried) < Self.unchangedWeight(slots, translated) {
            translated = retried
        }

        if wantsTraditionalChinese {
            translated = translated.map(Self.toTraditionalChinese)
        }

        let entry = CachedTranslation(
            version: Self.cacheVersion,
            sourceLanguage: source,
            targetLanguage: target,
            texts: translated,
            origin: .machineFallback
        )
        await store(entry, key: key)
        if Self.sameLanguage(source, target) { return (.sameLanguage(source), nil) }
        Self.logSource(
            LyricsTranslationSource.machineFallback.logLabel,
            trackId: trackId,
            detail: "src=\(source), lines=\(slots.count), batches=\(batches.count)"
        )
        return (
            .translated(lines: Self.rebuild(lines, slots: slots, translated: translated), sourceLanguage: source, fromCache: false),
            .machineFallback
        )
    }

    /// Silently pre-translates foreign-language lyrics in the background when an AI API key is
    /// configured and no permanent AI translation is cached yet. Shares its in-flight task with
    /// manual translate button taps so tapping mid-flight never fires a second API call.
    public func preTranslateIfEligible(
        trackId: String,
        lines: [LyricLine],
        targetLanguage: String,
        metadata: LyricsTranslationTrackMetadata? = nil
    ) async {
        let llmConfig = LLMLyricsConfigStore.shared.currentConfig()
        guard llmConfig.isConfigured else { return }
        let target = Self.normalizedTarget(targetLanguage)
        guard !target.kIsBlank, !lines.isEmpty else { return }
        let slots = Self.flatten(lines)
        guard !slots.isEmpty else { return }
        let wantsTraditionalChinese = Self.isTraditionalChineseTarget(target)
        let wantsChinese = Self.isChineseTarget(target)
        if wantsChinese, Self.isPredominantlyChinese(slots) { return }

        let key = Self.cacheKey(trackId: trackId, target: target, slots: slots)
        if let existing = await cached(key),
           existing.version == Self.cacheVersion,
           existing.texts.count == slots.count,
           existing.origin == .llmAI {
            return
        }
        guard !Task.isCancelled else { return }
        _ = await runSharedLLMTranslation(
            key: key,
            trackId: trackId,
            lines: lines,
            slots: slots,
            target: target,
            wantsTraditionalChinese: wantsTraditionalChinese,
            metadata: metadata,
            config: llmConfig,
            priority: .utility,
            patchMissingWithMachine: true
        )
    }

    private func runSharedLLMTranslation(
        key: String,
        trackId: String,
        lines: [LyricLine],
        slots: [TextSlot],
        target: String,
        wantsTraditionalChinese: Bool,
        metadata: LyricsTranslationTrackMetadata?,
        config: LLMLyricsConfig,
        priority: TaskPriority,
        patchMissingWithMachine: Bool
    ) async -> (result: TranslationResult, source: LyricsTranslationSource?)? {
        await inFlightLLM.run(key: key, priority: priority) { [self] in
            let started = ContinuousClock.now
            do {
                let mapped = try await LLMLyricsClient.translateSlots(
                    slots,
                    metadata: metadata,
                    targetLanguage: target,
                    config: config
                )
                guard !Task.isCancelled else { return nil }
                var finalTexts = Array(repeating: "", count: slots.count)
                var missingIndices: [Int] = []
                for (index, slot) in slots.enumerated() {
                    if let translated = mapped[index], !translated.kIsBlank {
                        finalTexts[index] = wantsTraditionalChinese ? Self.toTraditionalChinese(translated) : translated
                    } else if slot.sectionHeader || !Self.hasLetters(slot.text) {
                        finalTexts[index] = ""
                    } else {
                        // Leave omitted slot explicitly blank so subsequent indices NEVER shift forward.
                        finalTexts[index] = ""
                        missingIndices.append(index)
                    }
                }
                if patchMissingWithMachine, !missingIndices.isEmpty, missingIndices.count <= 15 {
                    let missingSlots = missingIndices.map { slots[$0] }
                    let missingBatch = Batch(slots: missingSlots, payload: Self.payload(missingSlots))
                    if let filled = try? await self.translateBatchResilient(missingBatch, target: target),
                       filled.translations.count == missingIndices.count {
                        for (offset, slotIndex) in missingIndices.enumerated() {
                            let piece = wantsTraditionalChinese
                                ? Self.toTraditionalChinese(filled.translations[offset])
                                : filled.translations[offset]
                            if !piece.kIsBlank {
                                finalTexts[slotIndex] = piece
                            }
                        }
                    }
                }
                let entry = CachedTranslation(
                    version: Self.cacheVersion,
                    sourceLanguage: "auto",
                    targetLanguage: target,
                    texts: finalTexts,
                    origin: .llmAI
                )
                await self.store(entry, key: key)
                let elapsed = started.duration(to: .now)
                let ms = Int(elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
                Self.logSource(
                    LyricsTranslationSource.llmAI.logLabel,
                    trackId: trackId,
                    detail: "provider=\(config.provider.rawValue), model=\(config.effectiveModel), matched=\(mapped.count)/\(slots.count), filled=\(missingIndices.count), ms=\(ms)"
                )
                return (
                    .translated(lines: Self.rebuild(lines, slots: slots, translated: finalTexts), sourceLanguage: "auto", fromCache: false),
                    .llmAI
                )
            } catch is CancellationError {
                return nil
            } catch {
                Self.logSource("AI 翻譯失敗，退回機翻兜底", trackId: trackId, detail: "provider=\(config.provider.rawValue), error=\(error.localizedDescription)")
                return nil
            }
        }
    }

    private static func logSource(_ sourceLabel: String, trackId: String, detail: String) {
        let id = trackId.isEmpty ? "-" : trackId
        let msg = "source=\(sourceLabel) track=\(id) \(detail)"
        lyricsLog.info("[LyricsTranslation] \(msg, privacy: .public)")
        DebugLog.i("LyricsTranslation", msg)
    }

    // MARK: Romanization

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

        await store(
            CachedTranslation(version: Self.cacheVersion, sourceLanguage: source, targetLanguage: "Latn", texts: romanized, origin: .machineFallback),
            key: key
        )
        return .romanized(lines: Self.rebuild(lines, slots: slots, translated: romanized), sourceLanguage: source, fromCache: false)
    }

    // MARK: Slots and batches

    struct TextSlot: Hashable, Sendable {
        let lineIndex: Int
        let background: Bool
        let text: String
        let sectionHeader: Bool
    }

    struct Batch: Hashable, Sendable {
        let slots: [TextSlot]
        let payload: String
    }

    struct BatchAnswer: Hashable, Sendable {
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

    /// Slots batched up to `maxBatchChars` and `maxBatchLines` so a whole song can be translated
    /// in one context-preserving pass.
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

    private static func numberedPayload(_ slots: [TextSlot]) -> String {
        slots.enumerated().map { index, slot in
            "[\(index + 1)] " + singleLine(slot.text)
        }.joined(separator: "\n")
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

    // MARK: Context-Aware Resilient Machine Translation Requests

    /// Translates a batch preserving full cross-line context:
    /// 1. Pure newline-joined whole-song context (`client=gtx`) — best natural grammar across lines.
    /// 2. Numbered-line context (`[1] ...`, `client=gtx`) mapped back by explicit line numbers.
    /// 3. Inline marker (`[[[0001]]]`, `client=gtx` then `client=dict-chrome-ex`).
    /// 4. Recursive half-split if a batch still fails line-count alignment.
    private func translateBatchResilient(
        _ batch: Batch,
        target: String,
        sourceLanguage: String = "auto",
        depth: Int = 0
    ) async throws -> BatchAnswer? {
        if let contextual = try? await requestBatchByNewline(batch, target: target, sourceLanguage: sourceLanguage) {
            return contextual
        }
        if batch.slots.count > 1,
           let numbered = try? await requestBatchByLineNumbers(batch, target: target, sourceLanguage: sourceLanguage) {
            return numbered
        }
        if let gtxMarker = try? await requestBatch(batch, target: target, sourceLanguage: sourceLanguage, client: "gtx") {
            return gtxMarker
        }
        if let chromeMarker = try? await requestBatch(batch, target: target, sourceLanguage: sourceLanguage, client: "dict-chrome-ex") {
            return chromeMarker
        }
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

    /// Sends the whole batch separated solely by `\n` so the NMT model sees full surrounding verse
    /// context without paragraph breaks disrupting sentence word order.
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
        let aligned = lines.count == batch.slots.count ? lines : lines.filter { !$0.isEmpty }
        guard aligned.count == batch.slots.count else { return nil }
        let cleaned = zip(batch.slots, aligned).map { slot, text in
            text.kIsBlank ? slot.text : text
        }
        return BatchAnswer(translations: cleaned, sourceLanguage: source.kIfBlank("und"), sourceWeight: joined.kLength)
    }

    /// Sends `[1] line1\n[2] line2...` preserving verse context and reconstructing exact slots by
    /// parsed line numbers even if an extra blank line appears.
    private func requestBatchByLineNumbers(
        _ batch: Batch,
        target: String,
        sourceLanguage: String = "auto"
    ) async throws -> BatchAnswer? {
        let joined = Self.numberedPayload(batch.slots)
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
        let rawLines = translated
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map(\.kTrimmed)
            .filter { !$0.isEmpty }

        var byIndex: [Int: String] = [:]
        byIndex.reserveCapacity(batch.slots.count)
        for raw in rawLines {
            guard let match = Self.numberedLinePrefix.firstMatch(in: raw),
                  let oneBased = Self.parseAsciiOrFullwidthInt(match.groupValues[1]),
                  oneBased >= 1, oneBased <= batch.slots.count else { continue }
            let idx = oneBased - 1
            let text = match.groupValues[2].kTrimmed
            if !text.isEmpty {
                byIndex[idx] = text
            }
        }
        guard byIndex.count == batch.slots.count else { return nil }
        let ordered = (0..<batch.slots.count).map { idx in
            let text = byIndex[idx] ?? ""
            return text.kIsBlank ? batch.slots[idx].text : text
        }
        return BatchAnswer(translations: ordered, sourceLanguage: source.kIfBlank("und"), sourceWeight: joined.kLength)
    }

    private static func parseAsciiOrFullwidthInt(_ raw: String) -> Int? {
        var ascii = ""
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            if (0x30...0x39).contains(v) {
                ascii.unicodeScalars.append(scalar)
            } else if (0xFF10...0xFF19).contains(v), let mapped = UnicodeScalar(v - 0xFF10 + 0x30) {
                ascii.unicodeScalars.append(mapped)
            } else {
                return nil
            }
        }
        return Int(ascii)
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
    private static let hansToHant = StringTransform(rawValue: "Hans-Hant")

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

    static func isChineseTarget(_ tag: String) -> Bool {
        let lower = tag.lowercased()
        return lower == "zh" || lower.hasPrefix("zh-") || lower.hasPrefix("zh_")
    }

    /// Returns true when the lyric sheet is already predominantly Chinese (both Traditional and
    /// Simplified, with negligible Japanese Kana or Korean Hangul) so Chinese songs skip LLM API calls.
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
        return han * 100 >= totalLetters * 50
    }

    static func hasLetters(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.letters.contains($0) }
    }

    static func toTraditionalChinese(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        if let transformed = text.applyingTransform(hansToHant, reverse: false) {
            return transformed
        }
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

    static func rebuild(_ original: [LyricLine], slots: [TextSlot], translated: [String]) -> [LyricLine] {
        var byLine = [Int: [(TextSlot, String)]]()
        for (slot, text) in zip(slots, translated) { byLine[slot.lineIndex, default: []].append((slot, text)) }
        return original.enumerated().map { index, line in
            var rebuilt = line
            guard !line.isGap else {
                rebuilt.text = ""
                rebuilt.words = []
                rebuilt.timingSource = nil
                return rebuilt
            }
            let entries = byLine[index] ?? []
            let lead = entries.first { !$0.0.background }
            let backing = entries.first { $0.0.background }
            let leadText: String
            if let lead {
                if lead.1.kIsBlank {
                    leadText = ""
                } else {
                    leadText = lead.0.sectionHeader ? "[" + lead.1 + "]" : lead.1
                }
            } else {
                leadText = ""
            }
            rebuilt.text = leadText
            rebuilt.words = retimeWords(line, leadText)
            rebuilt.timingSource = (!leadText.isEmpty && line.isWordSynced) ? line : nil
            if let source = line.background {
                var background = source
                let text = (backing?.1.kIsBlank ?? true) ? "" : (backing?.1 ?? "")
                background.text = text
                background.words = retimeWords(source, text)
                background.timingSource = (!text.isEmpty && source.isWordSynced) ? source : nil
                rebuilt.background = background
            }
            return rebuilt
        }
    }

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
        var origin: LyricsTranslationSource?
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
    func removeAll() {
        state.withLock { state in
            state.order.removeAll()
            state.values.removeAll()
        }
    }
}

/// Compressed JSON files under a caches directory, trimmed least-recently-used first to
/// `maxCacheBytes`.
actor LyricsTranslationDiskCache {
    private let directory: URL

    init(directory: URL) { self.directory = directory }

    private func file(_ key: String) -> URL { directory.appendingPathComponent(key + ".json.deflate") }

    func clearAll() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for url in files where url.pathExtension == "deflate" {
            try? FileManager.default.removeItem(at: url)
        }
    }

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

/// Single-flight coalescer shared between background pre-translation and foreground manual taps.
/// Multiple waiters for the same `cacheKey` await one underlying detached task; cancelling a
/// waiter only cancels the underlying network call once zero unique waiters remain.
private actor InFlightLLMTranslationCoalescer {
    typealias Outcome = (result: LyricsTranslator.TranslationResult, source: LyricsTranslationSource?)?

    private struct Entry {
        let id: UUID
        let task: Task<Outcome, Never>
        var waiters: Set<UUID>
    }

    private var entries: [String: Entry] = [:]

    func run(
        key: String,
        priority: TaskPriority,
        operation: @escaping @Sendable () async -> Outcome
    ) async -> Outcome {
        let waiterID = UUID()
        let entryID: UUID
        let task: Task<Outcome, Never>
        if var existing = entries[key] {
            existing.waiters.insert(waiterID)
            entries[key] = existing
            entryID = existing.id
            task = existing.task
        } else {
            let id = UUID()
            let created = Task.detached(priority: priority) {
                await operation()
            }
            entries[key] = Entry(id: id, task: created, waiters: [waiterID])
            entryID = id
            task = created
        }

        let outcome = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { await self.removeWaiter(key: key, entryID: entryID, waiterID: waiterID, cancelIfEmpty: true) }
        }
        removeWaiter(key: key, entryID: entryID, waiterID: waiterID, cancelIfEmpty: false)
        return outcome
    }

    private func removeWaiter(key: String, entryID: UUID, waiterID: UUID, cancelIfEmpty: Bool) {
        guard var existing = entries[key], existing.id == entryID else { return }
        existing.waiters.remove(waiterID)
        if existing.waiters.isEmpty {
            entries.removeValue(forKey: key)
            if cancelIfEmpty {
                existing.task.cancel()
            }
        } else {
            entries[key] = existing
        }
    }
}
