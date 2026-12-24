import BitChordCore
import Foundation
import Observation

/// The translation and romanization state machine behind the lyric panel: which language,
/// what has been asked for, what came back, and which version is on screen (Android:
/// `rememberLyricsTranslation` in `PlayerLyrics.kt`). Reset per track, per target language
/// and per lyric sheet — call `configure` whenever any of those change.
///
/// The original lyrics are never overwritten. Tapping the same button again returns to them
/// immediately, and a repeated toggle after success makes no request.
@MainActor
@Observable
public final class LyricsTranslationController {
    public enum State: Hashable, Sendable {
        case idle
        case loading
        case ready([LyricLine])
        /// Translation: already in the target language. Romanization: already Latin.
        case sameLanguage
    }

    public enum DisplayMode: String, Hashable, Sendable {
        case original
        case romanized
        case translated
    }

    /// Something the panel should tell the listener (Android showed these as toasts).
    public struct Notice: Hashable, Sendable, Identifiable {
        public enum Kind: Hashable, Sendable {
            /// "Lyrics are already in <language>".
            case alreadyInLanguage(languageName: String)
            case translationUnavailable
            case alreadyRomanized
            case romanizationUnavailable
        }

        public let id: Int
        public let kind: Kind
    }

    public private(set) var translationState: State = .idle
    public private(set) var romanizationState: State = .idle
    public private(set) var displayMode: DisplayMode = .original
    /// Bumped on every switch between versions — the trigger for the swap animation.
    public private(set) var transition = 0
    /// The latest notice, with a fresh id each time so the same message can re-appear.
    public private(set) var notice: Notice?
    /// The resolved target language code and its display name.
    public private(set) var targetLanguage = "en"
    public private(set) var targetLanguageName = "English"

    /// Cleaned primary lines when the loaded lyrics contain embedded bilingual pairs; nil when
    /// the raw session lines should be rendered as-is.
    public private(set) var primaryLines: [LyricLine]?
    /// Which translation tier supplied the active translation (for diagnostics/logging).
    public private(set) var translationSource: LyricsTranslationSource?

    private struct CachedTrackTranslation {
        let fingerprint: String
        let lines: [LyricLine]
        let source: LyricsTranslationSource?
    }

    private let translator: LyricsTranslator
    private var trackId = ""
    private var trackMetadata: LyricsTranslationTrackMetadata?
    private var lines: [LyricLine]?
    private var embeddedTranslation: [LyricLine]?
    private var noticeCounter = 0
    private var translationTask: Task<Void, Never>?
    private var romanizationTask: Task<Void, Never>?
    private var configuration = 0
    /// Whether the listener currently wants translation ON for the active track. Kept across
    /// same-track lyric refreshes, quality upgrades, and view rebuilds; cleared on track change.
    private var translationPreferred = false
    /// In-memory per-track translated cache keyed by `"<trackId>|<targetLanguage>"` so returning to
    /// a translated song or rebuilding views never drops translations.
    private var trackCache: [String: CachedTrackTranslation] = [:]
    private var trackCacheOrder: [String] = []
    private static let maxTrackCacheEntries = 24

    public init(translator: LyricsTranslator = .shared) {
        self.translator = translator
    }

    /// Point the controller at the current track, lyric sheet and language.
    ///
    /// - Same-track refreshes (e.g. audio quality upgrades, duration updates, or transient nil
    ///   reloads) preserve active translations and toggle state instead of wiping them.
    /// - Only a genuine switch to a different track resets translation state and cancels stale work.
    ///
    /// - Parameters:
    ///   - preferredLanguage: `LyricsPreferences.translationLanguage` (blank follows the app).
    ///   - appLanguageTag: the language BitChord is shown in; see `LyricsTranslationTarget`.
    public func configure(
        trackId: String,
        lines: [LyricLine]?,
        preferredLanguage: String,
        appLanguageTag: String = LyricsTranslationTarget.appLanguageTag,
        trackMetadata: LyricsTranslationTrackMetadata? = nil
    ) {
        let target = LyricsTranslationTarget.resolve(preferred: preferredLanguage, appLanguageTag: appLanguageTag)
        let name: String = Self.shouldConvertToTraditionalChinese(target)
            ? "繁體中文"
            : TranslationLanguage.displayName(for: target, in: Locale(identifier: appLanguageTag))

        let isSameTrack = !trackId.isEmpty && trackId == self.trackId

        // Guard against transient empty trackId/nil lines during view transitions or quality swaps
        // while the active track already holds translations.
        if isSameTrack && lines == nil && target == targetLanguage {
            targetLanguageName = name
            if trackMetadata != nil { self.trackMetadata = trackMetadata }
            return
        }

        if trackId == self.trackId && lines == self.lines && target == targetLanguage {
            targetLanguageName = name
            if trackMetadata != nil { self.trackMetadata = trackMetadata }
            ensureConsistencyIfNeeded()
            return
        }

        let targetChanged = target != targetLanguage
        let trackChanged = trackId != self.trackId
        let hadTranslationIntent = isSameTrack && !targetChanged && (
            translationPreferred || displayMode == .translated || translationState == .loading
        )

        self.trackId = trackId
        if let trackMetadata {
            self.trackMetadata = trackMetadata
        } else if trackChanged {
            self.trackMetadata = nil
        }
        self.lines = lines
        if let extracted = Self.extractEmbeddedBilingual(from: lines) {
            self.primaryLines = extracted.primary
            self.embeddedTranslation = extracted.translation
        } else {
            self.primaryLines = nil
            self.embeddedTranslation = nil
        }
        targetLanguage = target
        targetLanguageName = name

        let sourceLines = primaryLines ?? lines ?? []
        let fingerprint = Self.linesFingerprint(sourceLines)
        let cacheKey = Self.trackCacheKey(trackId: trackId, target: target)

        // Same-track refresh (e.g. quality upgrade or slightly updated timestamps): keep existing
        // translations intact without flashing or dropping Chinese lines.
        if isSameTrack && !targetChanged {
            if case .ready(let existing) = translationState, !sourceLines.isEmpty,
               let rebound = Self.rebind(existing, onto: sourceLines) {
                translationState = .ready(rebound)
                storeInTrackCache(key: cacheKey, fingerprint: fingerprint, lines: rebound, source: translationSource)
                if hadTranslationIntent {
                    displayMode = .translated
                    translationPreferred = true
                }
                return
            }
            if !sourceLines.isEmpty, let cached = trackCache[cacheKey], cached.fingerprint == fingerprint,
               let rebound = Self.rebind(cached.lines, onto: sourceLines) {
                translationState = .ready(rebound)
                translationSource = cached.source
                if hadTranslationIntent {
                    displayMode = .translated
                    translationPreferred = true
                }
                return
            }
            // If lines genuinely changed on the same track (e.g. user picked another lyrics
            // provider) while translation was ON, seamlessly re-translate instead of silently going blank.
            configuration += 1
            translationTask?.cancel()
            romanizationTask?.cancel()
            translationState = .idle
            translationSource = nil
            romanizationState = .idle
            if hadTranslationIntent && !sourceLines.isEmpty {
                translationPreferred = true
                displayMode = .original
                startTranslation(allowNotice: false)
            } else {
                displayMode = .original
                translationPreferred = false
            }
            return
        }

        // Genuinely different track or target language changed: cancel stale async tasks and reset.
        configuration += 1
        translationTask?.cancel()
        translationTask = nil
        romanizationTask?.cancel()
        romanizationTask = nil
        translationState = .idle
        translationSource = nil
        romanizationState = .idle
        displayMode = .original
        translationPreferred = false
        if trackChanged { transition = 0 }

        // Warm-restore from in-memory cache if this track was already translated earlier in the
        // session (leaves displayMode = .original so tapping A文 is instantaneous).
        if !trackId.isEmpty, !sourceLines.isEmpty,
           let cached = trackCache[cacheKey], cached.fingerprint == fingerprint,
           let rebound = Self.rebind(cached.lines, onto: sourceLines) {
            translationState = .ready(rebound)
            translationSource = cached.source
        }
    }

    /// Self-heals any mismatch where translation is toggled on (e.g. after a view rebuild or lock
    /// screen resume) but sub-lines are missing: restores immediately from cache or re-queries.
    public func ensureConsistencyIfNeeded() {
        let wantsTranslation = translationPreferred || displayMode == .translated
        guard wantsTranslation else { return }
        switch translationState {
        case .ready(let existing):
            if !existing.isEmpty {
                if displayMode != .translated { displayMode = .translated }
            } else {
                translationState = .idle
                startTranslation(allowNotice: false)
            }
        case .loading:
            break
        case .sameLanguage:
            translationPreferred = false
            if displayMode == .translated { displayMode = .original }
        case .idle:
            guard let source = primaryLines ?? lines, !source.isEmpty else { return }
            let cacheKey = Self.trackCacheKey(trackId: trackId, target: targetLanguage)
            let fingerprint = Self.linesFingerprint(source)
            if let embedded = embeddedTranslation, !embedded.isEmpty,
               let rebound = Self.rebind(embedded, onto: source) {
                translationState = .ready(rebound)
                translationSource = .embedded
                displayMode = .translated
                storeInTrackCache(key: cacheKey, fingerprint: fingerprint, lines: rebound, source: .embedded)
                return
            }
            if let cached = trackCache[cacheKey], cached.fingerprint == fingerprint,
               let rebound = Self.rebind(cached.lines, onto: source) {
                translationState = .ready(rebound)
                translationSource = cached.source
                displayMode = .translated
                return
            }
            startTranslation(allowNotice: false)
        }
    }

    public var showingTranslation: Bool {
        guard displayMode == .translated, case .ready(let ready) = translationState, !ready.isEmpty else { return false }
        return true
    }
    public var showingRomanization: Bool { displayMode == .romanized }

    /// What the one-line strip over the scrubber shows: the chosen version, or the original.
    /// If a specific row was left blank (e.g. instrumental gap or AI omitted a line to preserve
    /// strict 1-to-1 line alignment), falls back to the original line at that exact index.
    public var displayedLines: [LyricLine] {
        let orig = primaryLines ?? lines ?? []
        switch displayMode {
        case .translated:
            if case .ready(let ready) = translationState {
                guard ready.count == orig.count else { return ready }
                return zip(orig, ready).map { original, translated in
                    translated.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? original : translated
                }
            }
        case .romanized:
            if case .ready(let ready) = romanizationState {
                guard ready.count == orig.count else { return ready }
                return zip(orig, ready).map { original, romanized in
                    romanized.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? original : romanized
                }
            }
        case .original:
            break
        }
        return orig
    }

    /// What the panel draws in small type under each original line, Apple Music style. The
    /// panel itself always keeps the original words; one mode at a time by construction.
    public var subLines: [LyricLine]? {
        switch displayMode {
        case .translated: if case .ready(let lines) = translationState, !lines.isEmpty { return lines }
        case .romanized: if case .ready(let lines) = romanizationState, !lines.isEmpty { return lines }
        case .original: break
        }
        return nil
    }

    /// The translate button.
    public func toggleTranslation() {
        switch translationState {
        case .ready:
            let nextShow = !showingTranslation
            translationPreferred = nextShow
            displayMode = nextShow ? .translated : .original
            transition += 1
        case .loading:
            break
        case .sameLanguage:
            translationPreferred = false
            if displayMode == .translated { displayMode = .original }
            post(.alreadyInLanguage(languageName: targetLanguageName))
        case .idle:
            translationPreferred = true
            startTranslation(allowNotice: true)
        }
    }

    private func startTranslation(allowNotice: Bool) {
        guard let source = primaryLines ?? lines, !source.isEmpty else {
            translationPreferred = false
            return
        }
        let expectedTrackId = trackId
        let expectedTarget = targetLanguage
        let fingerprint = Self.linesFingerprint(source)
        let cacheKey = Self.trackCacheKey(trackId: expectedTrackId, target: expectedTarget)

        if let embedded = embeddedTranslation, !embedded.isEmpty,
           let rebound = Self.rebind(embedded, onto: source) {
            romanizationTask?.cancel()
            if romanizationState == .loading { romanizationState = .idle }
            translationState = .ready(rebound)
            translationSource = .embedded
            displayMode = .translated
            translationPreferred = true
            transition += 1
            storeInTrackCache(key: cacheKey, fingerprint: fingerprint, lines: rebound, source: .embedded)
            DebugLog.i("LyricsTranslation", "source=\(LyricsTranslationSource.embedded.logLabel) track=\(expectedTrackId)")
            return
        }

        if let cached = trackCache[cacheKey], cached.fingerprint == fingerprint,
           let rebound = Self.rebind(cached.lines, onto: source) {
            romanizationTask?.cancel()
            if romanizationState == .loading { romanizationState = .idle }
            translationState = .ready(rebound)
            translationSource = cached.source
            displayMode = .translated
            translationPreferred = true
            transition += 1
            return
        }

        translationState = .loading
        romanizationTask?.cancel()
        if romanizationState == .loading { romanizationState = .idle }
        translationTask?.cancel()
        let configuration = configuration
        let translator = translator
        let metadata = trackMetadata
        let wantsTraditional = Self.shouldConvertToTraditionalChinese(expectedTarget)
        // Execute all network I/O, NetEase alignment, and Hans-Hant conversion off MainActor.
        let worker = Task.detached(priority: .userInitiated) { () -> (LyricsTranslator.TranslationResult, LyricsTranslationSource?, [LyricLine]?) in
            let (result, origin) = await translator.translateWithSource(
                trackId: expectedTrackId,
                lines: source,
                targetLanguage: expectedTarget,
                metadata: metadata
            )
            guard case .translated(let translatedLines, _, _) = result else {
                return (result, origin, nil)
            }
            let finalLines = wantsTraditional ? Self.toTraditionalChinese(translatedLines) : translatedLines
            return (result, origin, finalLines)
        }
        translationTask = Task { @MainActor [weak self] in
            let (result, origin, preparedLines) = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self,
                  !Task.isCancelled,
                  self.trackId == expectedTrackId,
                  self.configuration == configuration else { return }
            switch result {
            case .translated:
                let rawLines = preparedLines ?? []
                let alignedLines = Self.rebind(rawLines, onto: source) ?? rawLines
                if !alignedLines.isEmpty && Self.hasMeaningfulDifference(source: source, translated: alignedLines) {
                    self.translationState = .ready(alignedLines)
                    self.translationSource = origin
                    self.displayMode = .translated
                    self.translationPreferred = true
                    self.transition += 1
                    self.storeInTrackCache(key: cacheKey, fingerprint: fingerprint, lines: alignedLines, source: origin)
                } else {
                    self.translationState = .sameLanguage
                    self.translationSource = nil
                    self.translationPreferred = false
                    if self.displayMode == .translated { self.displayMode = .original }
                    if allowNotice {
                        self.post(.alreadyInLanguage(languageName: self.targetLanguageName))
                    }
                }
            case .sameLanguage:
                self.translationState = .sameLanguage
                self.translationSource = nil
                self.translationPreferred = false
                if self.displayMode == .translated { self.displayMode = .original }
                if allowNotice {
                    self.post(.alreadyInLanguage(languageName: self.targetLanguageName))
                }
            case .unavailable:
                self.translationState = .idle
                self.translationSource = nil
                self.translationPreferred = false
                if self.displayMode == .translated { self.displayMode = .original }
                if allowNotice {
                    self.post(.translationUnavailable)
                }
            }
        }
    }

    /// Clears in-memory per-track translated caches and resets current translation state so the
    /// next toggle re-fetches fresh translations (used after clearing translation cache or changing
    /// AI provider/model settings).
    public func clearMemoryCache() {
        trackCache.removeAll()
        trackCacheOrder.removeAll()
        translationTask?.cancel()
        translationTask = nil
        configuration += 1
        translationState = .idle
        translationSource = nil
        if displayMode == .translated {
            displayMode = .original
        }
        translationPreferred = false
    }

    private func storeInTrackCache(key: String, fingerprint: String, lines: [LyricLine], source: LyricsTranslationSource?) {
        guard !key.isEmpty, !lines.isEmpty else { return }
        trackCache[key] = CachedTrackTranslation(fingerprint: fingerprint, lines: lines, source: source)
        trackCacheOrder.removeAll { $0 == key }
        trackCacheOrder.append(key)
        while trackCacheOrder.count > Self.maxTrackCacheEntries {
            let oldest = trackCacheOrder.removeFirst()
            trackCache.removeValue(forKey: oldest)
        }
    }

    private static func trackCacheKey(trackId: String, target: String) -> String {
        "\(trackId)|\(target.lowercased())"
    }

    private static func linesFingerprint(_ lines: [LyricLine]) -> String {
        var hasher = Hasher()
        hasher.combine(lines.count)
        for line in lines {
            hasher.combine(line.text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return "\(lines.count):\(hasher.finalize())"
    }

    /// Re-binds translated lines 1-to-1 onto `source`'s exact timestamps, end times, and alignment
    /// so slight timestamp shifts never cause index/timestamp mismatches in the UI.
    private static func rebind(_ translated: [LyricLine], onto source: [LyricLine]) -> [LyricLine]? {
        guard !translated.isEmpty, translated.count == source.count else { return nil }
        return zip(source, translated).map { orig, trans in
            let safeText = orig.isGap ? "" : trans.text
            let safeWords = orig.isGap || safeText.isEmpty ? [] : trans.words
            return LyricLine(
                timeMs: orig.timeMs,
                text: safeText,
                words: safeWords,
                sungUntilMs: orig.sungUntilMs,
                background: orig.isGap ? nil : trans.background,
                alignment: orig.alignment,
                timingSource: (orig.isGap || safeText.isEmpty) ? nil : orig
            )
        }
    }

    /// The romanize button.
    public func toggleRomanization() {
        switch romanizationState {
        case .ready:
            displayMode = showingRomanization ? .original : .romanized
            transition += 1
        case .loading:
            break
        case .sameLanguage:
            post(.alreadyRomanized)
        case .idle:
            guard let source = lines, !source.isEmpty else { return }
            romanizationState = .loading
            translationTask?.cancel()
            if translationState == .loading { translationState = .idle }
            romanizationTask?.cancel()
            let configuration = configuration
            let (trackId, target, translator) = (trackId, targetLanguage, translator)
            romanizationTask = Task { [weak self] in
                let result = await translator.romanize(trackId: trackId, lines: source, targetLanguage: target)
                guard let self, self.configuration == configuration, !Task.isCancelled else { return }
                switch result {
                case .romanized(let lines, _, _):
                    self.romanizationState = .ready(lines)
                    self.displayMode = .romanized
                    self.transition += 1
                case .alreadyRomanized:
                    self.romanizationState = .sameLanguage
                    self.post(.alreadyRomanized)
                case .unavailable:
                    self.romanizationState = .idle
                    self.post(.romanizationUnavailable)
                }
            }
        }
    }

    /// Waits for whichever request is in flight; for tests and previews.
    func settle() async {
        await translationTask?.value
        await romanizationTask?.value
    }

    private func post(_ kind: Notice.Kind) {
        noticeCounter += 1
        notice = Notice(id: noticeCounter, kind: kind)
    }

    // MARK: - Bilingual detection & Traditional Chinese normalization

    private nonisolated static func shouldConvertToTraditionalChinese(_ target: String) -> Bool {
        let lower = target.lowercased()
        return lower == "zh-tw" || lower == "zh-hk" || lower == "zh-mo" || lower.contains("hant") || lower == "zh"
    }

    private nonisolated static func toTraditionalChinese(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        if let transformed = text.applyingTransform(StringTransform(rawValue: "Hans-Hant"), reverse: false) {
            return transformed
        }
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, "Hans-Hant" as CFString, false)
        return mutable as String
    }

    private nonisolated static func toTraditionalChinese(_ line: LyricLine) -> LyricLine {
        let convertedText = toTraditionalChinese(line.text)
        let convertedWords = line.words.map { word in
            LyricWord(startMs: word.startMs, endMs: word.endMs, text: toTraditionalChinese(word.text))
        }
        let convertedBackground = line.background.map { toTraditionalChinese($0) }
        return LyricLine(
            timeMs: line.timeMs,
            text: convertedText,
            words: convertedWords,
            sungUntilMs: line.sungUntilMs,
            background: convertedBackground,
            alignment: line.alignment,
            timingSource: line.timingSource
        )
    }

    private nonisolated static func toTraditionalChinese(_ lines: [LyricLine]) -> [LyricLine] {
        lines.map { toTraditionalChinese($0) }
    }

    /// Detects lyrics that already carry an embedded bilingual track — either as two lines inside
    /// a single entry (`"Original\n中文翻譯"`) or as adjacent duplicate-timestamp entries — and
    /// splits them into clean original lines plus Traditional Chinese sub-lines aligned 1-to-1.
    private static func extractEmbeddedBilingual(
        from lines: [LyricLine]?
    ) -> (primary: [LyricLine], translation: [LyricLine])? {
        guard let lines, lines.count >= 2 else { return nil }

        // Pattern 1: Single line containing newline separating foreign original + Chinese translation.
        var newlineMatches = 0
        var nlPrimary: [LyricLine] = []
        var nlTranslation: [LyricLine] = []
        nlPrimary.reserveCapacity(lines.count)
        nlTranslation.reserveCapacity(lines.count)

        for line in lines {
            if line.text.contains("\n") {
                let parts = line.text
                    .split(separator: "\n", omittingEmptySubsequences: true)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if parts.count == 2,
                   isLikelyForeignOriginal(parts[0]),
                   isLikelyChinese(parts[1]) {
                    newlineMatches += 1
                    let orig = LyricLine(
                        timeMs: line.timeMs,
                        text: parts[0],
                        words: [],
                        sungUntilMs: line.sungUntilMs,
                        background: line.background,
                        alignment: line.alignment
                    )
                    let translated = LyricLine(
                        timeMs: line.timeMs,
                        text: toTraditionalChinese(parts[1]),
                        sungUntilMs: line.sungUntilMs,
                        alignment: line.alignment,
                        timingSource: orig
                    )
                    nlPrimary.append(orig)
                    nlTranslation.append(translated)
                    continue
                }
            }
            nlPrimary.append(line)
            nlTranslation.append(line)
        }
        let nonEmptyCount = lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
        if newlineMatches >= 3 && newlineMatches * 100 >= max(nonEmptyCount, 1) * 60 {
            return (nlPrimary, nlTranslation)
        }

        // Pattern 2: Adjacent lines with identical (or <= 20 ms) timestamp pairing foreign + Chinese.
        var pairedMatches = 0
        var pairPrimary: [LyricLine] = []
        var pairTranslation: [LyricLine] = []
        pairPrimary.reserveCapacity(lines.count)
        pairTranslation.reserveCapacity(lines.count)

        var index = 0
        while index < lines.count {
            if index + 1 < lines.count {
                let first = lines[index]
                let second = lines[index + 1]
                if abs(first.timeMs - second.timeMs) <= 20 {
                    if isLikelyForeignOriginal(first.text) && isLikelyChinese(second.text) {
                        pairedMatches += 1
                        pairPrimary.append(first)
                        pairTranslation.append(
                            LyricLine(
                                timeMs: first.timeMs,
                                text: toTraditionalChinese(second.text),
                                sungUntilMs: first.sungUntilMs ?? second.sungUntilMs,
                                alignment: first.alignment,
                                timingSource: first
                            )
                        )
                        index += 2
                        continue
                    } else if isLikelyChinese(first.text) && isLikelyForeignOriginal(second.text) {
                        pairedMatches += 1
                        pairPrimary.append(second)
                        pairTranslation.append(
                            LyricLine(
                                timeMs: second.timeMs,
                                text: toTraditionalChinese(first.text),
                                sungUntilMs: second.sungUntilMs ?? first.sungUntilMs,
                                alignment: second.alignment,
                                timingSource: second
                            )
                        )
                        index += 2
                        continue
                    }
                }
            }
            let single = lines[index]
            pairPrimary.append(single)
            pairTranslation.append(single)
            index += 1
        }
        let estimatedPrimary = max(nonEmptyCount - pairedMatches, 1)
        if pairedMatches >= 3 && pairedMatches * 100 >= estimatedPrimary * 60 {
            return (pairPrimary, pairTranslation)
        }

        return nil
    }

    private static func hasMeaningfulDifference(source: [LyricLine], translated: [LyricLine]) -> Bool {
        zip(source, translated).contains { orig, trans in
            let a = orig.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let b = trans.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !a.isEmpty && !b.isEmpty && a != b
        }
    }

    private static func isLikelyChinese(_ text: String) -> Bool {
        var cjk = 0
        var letters = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            // Kana or Hangul means Japanese / Korean rather than pure Chinese translation.
            if (0x3040...0x30FF).contains(v) || (0xAC00...0xD7AF).contains(v) || (0x1100...0x11FF).contains(v) {
                return false
            }
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                cjk += 1
                letters += 1
            } else if CharacterSet.letters.contains(scalar) {
                letters += 1
            }
        }
        return cjk >= 1 && letters > 0 && (cjk * 100 / letters) >= 35
    }

    private static func isLikelyForeignOriginal(_ text: String) -> Bool {
        var hasForeignScript = false
        var latin = 0
        var cjk = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x3040...0x30FF).contains(v) || (0xAC00...0xD7AF).contains(v) || (0x1100...0x11FF).contains(v) {
                hasForeignScript = true
            } else if (0x0041...0x005A).contains(v) || (0x0061...0x007A).contains(v) || (0x00C0...0x024F).contains(v) {
                latin += 1
            } else if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                cjk += 1
            }
        }
        if hasForeignScript { return true }
        return latin >= 2 && latin > cjk * 2
    }
}
