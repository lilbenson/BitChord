import BitChordCore
import Foundation
import os

/// Supported LLM providers for whole-song context-aware lyric translation.
public enum LLMLyricsProvider: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case gemini
    case openAICompatible

    public var id: String { rawValue }

    public var defaultBaseURL: String {
        switch self {
        case .gemini:
            return "https://generativelanguage.googleapis.com/v1beta"
        case .openAICompatible:
            return "https://api.openai.com/v1"
        }
    }

    public var defaultModel: String {
        switch self {
        case .gemini:
            return "gemini-2.5-flash-lite"
        case .openAICompatible:
            return "gpt-4o-mini"
        }
    }

    public var suggestedModels: [String] {
        switch self {
        case .gemini:
            return ["gemini-2.5-flash-lite", "gemini-2.5-flash", "gemini-2.0-flash"]
        case .openAICompatible:
            return ["gpt-4o-mini", "deepseek-chat", "google/gemini-2.5-flash"]
        }
    }

    public var keychainAccount: String {
        switch self {
        case .gemini: return "llm_lyrics_api_key_gemini"
        case .openAICompatible: return "llm_lyrics_api_key_openai_compat"
        }
    }
}

/// Immutable snapshot of the user's LLM lyric translation configuration.
public struct LLMLyricsConfig: Hashable, Sendable {
    public var enabled: Bool
    public var provider: LLMLyricsProvider
    public var apiKey: String
    public var baseURL: String
    public var model: String

    public init(
        enabled: Bool = true,
        provider: LLMLyricsProvider = .gemini,
        apiKey: String = "",
        baseURL: String = "",
        model: String = ""
    ) {
        self.enabled = enabled
        self.provider = provider
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.model = model
    }

    public var trimmedAPIKey: String {
        apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isConfigured: Bool {
        enabled && !trimmedAPIKey.isEmpty
    }

    public var effectiveBaseURL: String {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? provider.defaultBaseURL : trimmed
    }

    public var effectiveModel: String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? provider.defaultModel : trimmed
    }
}

/// Persists non-secret LLM preferences in `UserDefaults` and stores API keys exclusively in
/// iOS Keychain (via `BitChordCore.KeychainStore`). Maintains an in-memory cache guarded by
/// `NSLock` so reading active config never blocks `@MainActor` with Keychain I/O.
public final class LLMLyricsConfigStore: @unchecked Sendable {
    public static let shared = LLMLyricsConfigStore()

    private enum Keys {
        static let enabled = "BitChord.LLMLyrics.enabled"
        static let provider = "BitChord.LLMLyrics.provider"
        static let baseURLPrefix = "BitChord.LLMLyrics.baseURL."
        static let modelPrefix = "BitChord.LLMLyrics.model."
    }

    private let defaults: UserDefaults
    private let credentials: any CredentialStoring
    private let lock = NSLock()
    private var cachedConfig: LLMLyricsConfig?

    public init(
        defaults: UserDefaults = .standard,
        credentials: any CredentialStoring = KeychainStore()
    ) {
        self.defaults = defaults
        self.credentials = credentials
    }

    /// Returns the active LLM configuration (cached in memory after initial load).
    public func currentConfig() -> LLMLyricsConfig {
        if let cached = lock.withLock({ cachedConfig }) {
            return cached
        }
        let loaded = loadFromStorage()
        lock.withLock { cachedConfig = loaded }
        return loaded
    }

    /// Reads the saved configuration for a specific provider (used when switching provider tabs in Settings).
    public func config(for provider: LLMLyricsProvider) -> LLMLyricsConfig {
        let enabled = defaults.object(forKey: Keys.enabled) as? Bool ?? true
        let baseURL = defaults.string(forKey: Keys.baseURLPrefix + provider.rawValue) ?? ""
        let model = defaults.string(forKey: Keys.modelPrefix + provider.rawValue) ?? ""
        let key = (try? credentials.string(forKey: provider.keychainAccount)) ?? ""
        return LLMLyricsConfig(
            enabled: enabled,
            provider: provider,
            apiKey: key,
            baseURL: baseURL,
            model: model
        )
    }

    /// Saves preferences and writes the API key into iOS Keychain (empty key removes the item).
    public func save(_ config: LLMLyricsConfig) {
        let trimmedKey = config.trimmedAPIKey
        let trimmedURL = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = config.model.trimmingCharacters(in: .whitespacesAndNewlines)

        defaults.set(config.enabled, forKey: Keys.enabled)
        defaults.set(config.provider.rawValue, forKey: Keys.provider)
        defaults.set(trimmedURL, forKey: Keys.baseURLPrefix + config.provider.rawValue)
        defaults.set(trimmedModel, forKey: Keys.modelPrefix + config.provider.rawValue)

        do {
            try credentials.setString(trimmedKey.isEmpty ? nil : trimmedKey, forKey: config.provider.keychainAccount)
        } catch {
            DebugLog.w("LLMLyrics", "Keychain save failed: \(error.localizedDescription)")
        }

        let normalized = LLMLyricsConfig(
            enabled: config.enabled,
            provider: config.provider,
            apiKey: trimmedKey,
            baseURL: trimmedURL,
            model: trimmedModel
        )
        lock.withLock { cachedConfig = normalized }
    }

    /// Deletes the Keychain API key for `provider` and refreshes the in-memory snapshot.
    public func clearAPIKey(for provider: LLMLyricsProvider) {
        try? credentials.removeValue(forKey: provider.keychainAccount)
        let reloaded = loadFromStorage()
        lock.withLock { cachedConfig = reloaded }
    }

    private func loadFromStorage() -> LLMLyricsConfig {
        let rawProvider = defaults.string(forKey: Keys.provider) ?? LLMLyricsProvider.gemini.rawValue
        let provider = LLMLyricsProvider(rawValue: rawProvider) ?? .gemini
        return config(for: provider)
    }
}

/// Errors surfaced by `LLMLyricsClient` (used for diagnostics and the Settings connection test).
public enum LLMLyricsError: LocalizedError, Sendable {
    case missingAPIKey
    case invalidEndpoint(String)
    case httpError(statusCode: Int, detail: String)
    case malformedResponse(String)
    case insufficientCoverage(matched: Int, total: Int)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "未填入 API Key"
        case .invalidEndpoint(let raw):
            return "無效的 API 端點網址：\(raw)"
        case .httpError(let code, let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "HTTP \(code)" : "HTTP \(code)：\(trimmed)"
        case .malformedResponse(let reason):
            return "模型回傳格式無法解析（\(reason)）"
        case .insufficientCoverage(let matched, let total):
            return "譯文行數不足（\(matched)/\(total)）"
        }
    }
}

/// Whole-song context-aware LLM lyrics translator.
///
/// Always executes off `@MainActor` via a dedicated ephemeral `URLSession`. Sends the full song
/// (title, artist, and 0-based indexed lines) so idioms, metaphors, and narrative context are
/// preserved, and parses a strict line-index JSON contract so a missing line can NEVER shift
/// subsequent timestamps.
public enum LLMLyricsClient {

    private static let maxLinesPerRequest = 120
    private static let requestTimeout: TimeInterval = 20.0
    private static let testTimeout: TimeInterval = 12.0

    /// Dedicated URLSession isolated from playback and artwork pools.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = 28.0
        config.httpMaximumConnectionsPerHost = 4
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    /// Verifies that `config` (API key, endpoint, and model) responds with a valid indexed JSON
    /// translation. Returns latency in milliseconds on success.
    public static func testConnection(config: LLMLyricsConfig) async -> Result<(model: String, elapsedMs: Int), LLMLyricsError> {
        guard !config.trimmedAPIKey.isEmpty else { return .failure(.missingAPIKey) }
        let worker = Task.detached(priority: .userInitiated) { () -> Result<(model: String, elapsedMs: Int), LLMLyricsError> in
            let started = ContinuousClock.now
            let sample = [(0, "Hold my hand, everything will be okay")]
            do {
                let raw = try await requestChunk(
                    indexedLines: sample,
                    title: "Connection Check",
                    artist: "",
                    targetLanguage: "zh-TW",
                    config: config,
                    timeout: testTimeout
                )
                guard let parsed = parseIndexedTranslations(raw, expectedIndices: [0]),
                      let text = parsed[0], !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return .failure(.malformedResponse("未包含索引 0 的有效譯文"))
                }
                let elapsed = started.duration(to: .now)
                let ms = Int(elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
                return .success((model: config.effectiveModel, elapsedMs: max(1, ms)))
            } catch let llmError as LLMLyricsError {
                return .failure(llmError)
            } catch {
                return .failure(.httpError(statusCode: 0, detail: error.localizedDescription))
            }
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    /// Order-preserving exact-line deduplication result: sends only unique trimmed lines (keeping
    /// each line's first-occurrence slot index `i`) and maps each canonical index back to all
    /// original slot indices sharing the exact same line (such as repeated choruses).
    struct DeduplicatedLines: Equatable, Sendable {
        let uniqueIndexedLines: [(Int, String)]
        let duplicateGroups: [Int: [Int]]

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.uniqueIndexedLines.count == rhs.uniqueIndexedLines.count
                && zip(lhs.uniqueIndexedLines, rhs.uniqueIndexedLines).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
                && lhs.duplicateGroups == rhs.duplicateGroups
        }
    }

    static func deduplicateLines(_ translatable: [(Int, String)]) -> DeduplicatedLines {
        var unique: [(Int, String)] = []
        var canonicalByKey: [String: Int] = [:]
        var groups: [Int: [Int]] = [:]
        unique.reserveCapacity(translatable.count)
        canonicalByKey.reserveCapacity(translatable.count)

        for (slotIndex, text) in translatable {
            let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let existingCanonical = canonicalByKey[key] {
                groups[existingCanonical, default: [existingCanonical]].append(slotIndex)
            } else {
                canonicalByKey[key] = slotIndex
                unique.append((slotIndex, text))
                groups[slotIndex] = [slotIndex]
            }
        }
        return DeduplicatedLines(uniqueIndexedLines: unique, duplicateGroups: groups)
    }

    /// Translates `slots` in 1 whole-song call (or 2 calls for > 120 unique lines), deduplicating
    /// identical lines (e.g. choruses) before sending to cut generation latency and keep repeated
    /// lines 100% consistent, then expanding translations back to every original slot index.
    static func translateSlots(
        _ slots: [LyricsTranslator.TextSlot],
        metadata: LyricsTranslationTrackMetadata?,
        targetLanguage: String,
        config: LLMLyricsConfig
    ) async throws -> [Int: String] {
        guard config.isConfigured else { throw LLMLyricsError.missingAPIKey }
        guard !slots.isEmpty else { return [:] }

        // Only send slots that actually contain letters (skip pure punctuation / instrumental marks).
        let translatable: [(Int, String)] = slots.enumerated().compactMap { index, slot in
            guard !slot.sectionHeader, LyricsTranslator.hasLetters(slot.text) else { return nil }
            return (index, slot.text)
        }
        guard !translatable.isEmpty else { return [:] }

        let deduped = deduplicateLines(translatable)
        let uniqueLines = deduped.uniqueIndexedLines
        let title = metadata?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let artist = metadata?.artist.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        // Split only ultra-long tracks (> 120 unique lyrical lines) so normal songs stay in 1 call.
        var chunks: [[(Int, String)]] = []
        var cursor = 0
        while cursor < uniqueLines.count {
            let end = min(cursor + maxLinesPerRequest, uniqueLines.count)
            chunks.append(Array(uniqueLines[cursor..<end]))
            cursor = end
        }

        var uniqueTranslated: [Int: String] = [:]
        uniqueTranslated.reserveCapacity(uniqueLines.count)
        for chunk in chunks {
            try Task.checkCancellation()
            let raw = try await requestChunk(
                indexedLines: chunk,
                title: title,
                artist: artist,
                targetLanguage: targetLanguage,
                config: config,
                timeout: requestTimeout
            )
            let expectedSet = Set(chunk.map(\.0))
            guard let parsed = parseIndexedTranslations(raw, expectedIndices: expectedSet) else {
                throw LLMLyricsError.malformedResponse("無法解析行號對應 JSON")
            }
            for (idx, text) in parsed {
                uniqueTranslated[idx] = text
            }
        }

        // Require at least 70% unique-line coverage so a truncated answer triggers clean fallback.
        let minRequired = max(1, (uniqueLines.count * 70 + 99) / 100)
        guard uniqueTranslated.count >= minRequired else {
            throw LLMLyricsError.insufficientCoverage(matched: uniqueTranslated.count, total: uniqueLines.count)
        }

        // Expand each unique translation back to every duplicate slot index (preserving exact timing).
        var merged: [Int: String] = [:]
        merged.reserveCapacity(translatable.count)
        for (canonicalIndex, text) in uniqueTranslated {
            if let targets = deduped.duplicateGroups[canonicalIndex] {
                for slotIndex in targets {
                    merged[slotIndex] = text
                }
            } else {
                merged[canonicalIndex] = text
            }
        }
        return merged
    }

    // MARK: - Prompt Construction

    private static func systemPrompt(for targetLanguage: String) -> String {
        if LyricsTranslator.isTraditionalChineseTarget(targetLanguage) {
            return """
            你是一位頂尖的台灣流行音樂歌詞翻譯家。請先閱讀整首歌詞，理解歌曲的情緒、隱喻、雙關語、口語俚語與前後文脈絡，再將每一句歌詞意譯為自然流暢的「台灣繁體中文」。

            嚴格規則：
            1. 語感自然口語、貼近台灣流行歌詞風格，避免生硬翻譯腔，嚴禁使用中國大陸慣用語（如視頻、信息、質量、咱們、啥、給力等）。
            2. 精準傳達原詞涵義與情感張力，不要逐字死翻，也不要在譯文中加註解、括號說明或額外解釋。
            3. 純感嘆詞或人名（如 Oh、Yeah、Ooh、Na na na）可自然保留或簡潔呈現。
            4. 必須嚴格依照輸入 JSON 的整數行號 `i` 一對一輸出，不可合併兩行、不可拆行、不可更改或遺漏行號。
            5. 僅回傳合法 JSON 物件：`{"translations":[{"i":0,"t":"譯文"},...]}`，不可包含任何 Markdown 標記或多餘文字。
            """
        }
        return """
        You are an expert pop music lyric translator. Read the entire song first to understand its mood, metaphors, wordplay, slang, and context, then translate each line naturally into \(targetLanguage).

        Strict rules:
        1. Preserve emotional resonance and natural lyrical phrasing rather than stiff word-for-word literal translation. Do not add notes or explanations.
        2. Output a strict 1-to-1 mapping using the exact integer line index `i` from the input. Never merge lines, split lines, or shift indices.
        3. Respond ONLY with a valid JSON object: `{"translations":[{"i":0,"t":"translated line"},...]}` with no markdown fences or extra commentary.
        """
    }

    private static func userPayloadJSON(
        indexedLines: [(Int, String)],
        title: String,
        artist: String
    ) throws -> String {
        var payload: [String: Any] = [
            "lines": indexedLines.map { ["i": $0.0, "t": $0.1] },
        ]
        if !title.isEmpty { payload["title"] = title }
        if !artist.isEmpty { payload["artist"] = artist }
        let data = try JSONSerialization.data(withJSONObject: payload, options: [])
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - HTTP Requests

    private static func requestChunk(
        indexedLines: [(Int, String)],
        title: String,
        artist: String,
        targetLanguage: String,
        config: LLMLyricsConfig,
        timeout: TimeInterval
    ) async throws -> String {
        let sysPrompt = systemPrompt(for: targetLanguage)
        let userJSON = try userPayloadJSON(indexedLines: indexedLines, title: title, artist: artist)
        switch config.provider {
        case .gemini:
            return try await requestGemini(
                systemPrompt: sysPrompt,
                userJSON: userJSON,
                config: config,
                timeout: timeout
            )
        case .openAICompatible:
            return try await requestOpenAICompatible(
                systemPrompt: sysPrompt,
                userJSON: userJSON,
                config: config,
                timeout: timeout
            )
        }
    }

    private static func requestGemini(
        systemPrompt: String,
        userJSON: String,
        config: LLMLyricsConfig,
        timeout: TimeInterval
    ) async throws -> String {
        let base = trimTrailingSlashes(config.effectiveBaseURL)
        let model = config.effectiveModel
        let encodedModel = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? model
        let urlString: String
        if base.contains(":generateContent") {
            urlString = base
        } else {
            urlString = "\(base)/models/\(encodedModel):generateContent"
        }
        guard let url = URL(string: urlString) else {
            throw LLMLyricsError.invalidEndpoint(urlString)
        }

        let disableThinking = model.lowercased().contains("2.5")
        do {
            return try await sendGeminiRequest(
                url: url,
                apiKey: config.trimmedAPIKey,
                systemPrompt: systemPrompt,
                userJSON: userJSON,
                includeThinkingZero: disableThinking,
                timeout: timeout
            )
        } catch LLMLyricsError.httpError(let code, _) where code == 400 && disableThinking {
            // Some third-party Gemini proxies or older model aliases reject `thinkingConfig`.
            return try await sendGeminiRequest(
                url: url,
                apiKey: config.trimmedAPIKey,
                systemPrompt: systemPrompt,
                userJSON: userJSON,
                includeThinkingZero: false,
                timeout: timeout
            )
        }
    }

    private static func sendGeminiRequest(
        url: URL,
        apiKey: String,
        systemPrompt: String,
        userJSON: String,
        includeThinkingZero: Bool,
        timeout: TimeInterval
    ) async throws -> String {
        var generationConfig: [String: Any] = [
            "temperature": 0.35,
            "responseMimeType": "application/json",
            "responseSchema": [
                "type": "OBJECT",
                "properties": [
                    "translations": [
                        "type": "ARRAY",
                        "items": [
                            "type": "OBJECT",
                            "properties": [
                                "i": ["type": "INTEGER"],
                                "t": ["type": "STRING"],
                            ],
                            "required": ["i", "t"],
                        ],
                    ],
                ],
                "required": ["translations"],
            ],
        ]
        if includeThinkingZero {
            generationConfig["thinkingConfig"] = ["thinkingBudget": 0]
        }

        let body: [String: Any] = [
            "systemInstruction": [
                "parts": [["text": systemPrompt]],
            ],
            "contents": [
                [
                    "role": "user",
                    "parts": [["text": userJSON]],
                ],
            ],
            "generationConfig": generationConfig,
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LLMLyricsError.malformedResponse("無效的 HTTP 回應")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw LLMLyricsError.httpError(statusCode: http.statusCode, detail: extractAPIErrorMessage(from: data))
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let first = candidates.first,
              let content = first["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else {
            throw LLMLyricsError.malformedResponse("Gemini 回應缺少 candidates")
        }
        let text = parts.compactMap { $0["text"] as? String }.joined()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LLMLyricsError.malformedResponse("Gemini 回傳空內容")
        }
        return text
    }

    private static func requestOpenAICompatible(
        systemPrompt: String,
        userJSON: String,
        config: LLMLyricsConfig,
        timeout: TimeInterval
    ) async throws -> String {
        let base = trimTrailingSlashes(config.effectiveBaseURL)
        let urlString: String
        if base.lowercased().hasSuffix("/chat/completions") {
            urlString = base
        } else {
            urlString = "\(base)/chat/completions"
        }
        guard let url = URL(string: urlString) else {
            throw LLMLyricsError.invalidEndpoint(urlString)
        }

        do {
            return try await sendOpenAIRequest(
                url: url,
                apiKey: config.trimmedAPIKey,
                model: config.effectiveModel,
                systemPrompt: systemPrompt,
                userJSON: userJSON,
                includeResponseFormat: true,
                timeout: timeout
            )
        } catch LLMLyricsError.httpError(let code, _) where code == 400 {
            // Retry without `response_format` for OpenAI-compatible gateways that don't support it.
            return try await sendOpenAIRequest(
                url: url,
                apiKey: config.trimmedAPIKey,
                model: config.effectiveModel,
                systemPrompt: systemPrompt,
                userJSON: userJSON,
                includeResponseFormat: false,
                timeout: timeout
            )
        }
    }

    private static func sendOpenAIRequest(
        url: URL,
        apiKey: String,
        model: String,
        systemPrompt: String,
        userJSON: String,
        includeResponseFormat: Bool,
        timeout: TimeInterval
    ) async throws -> String {
        var body: [String: Any] = [
            "model": model,
            "temperature": 0.35,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userJSON],
            ],
        ]
        if includeResponseFormat {
            body["response_format"] = ["type": "json_object"]
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LLMLyricsError.malformedResponse("無效的 HTTP 回應")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw LLMLyricsError.httpError(statusCode: http.statusCode, detail: extractAPIErrorMessage(from: data))
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LLMLyricsError.malformedResponse("回應缺少 choices[0].message.content")
        }
        return content
    }

    // MARK: - Strict Index-Mapped JSON Parsing

    /// Parses LLM JSON output strictly by explicit integer index `i` (never positional array index),
    /// ensuring a skipped or reordered item can NEVER shift subsequent lyric timestamps.
    static func parseIndexedTranslations(_ rawText: String, expectedIndices: Set<Int>) -> [Int: String]? {
        let cleaned = stripMarkdownCodeFence(rawText)
        guard let data = cleaned.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) else {
            // Last-resort extraction of the outermost `{...}` or `[...]` block.
            guard let extracted = extractOutermostJSON(from: cleaned),
                  let extractedData = extracted.data(using: .utf8),
                  let extractedJSON = try? JSONSerialization.jsonObject(with: extractedData) else {
                return nil
            }
            return decodeIndexMap(from: extractedJSON, expectedIndices: expectedIndices)
        }
        return decodeIndexMap(from: json, expectedIndices: expectedIndices)
    }

    private static func decodeIndexMap(from json: Any, expectedIndices: Set<Int>) -> [Int: String]? {
        var result: [Int: String] = [:]

        func consumeArray(_ items: [[String: Any]]) {
            for item in items {
                let rawIndex = item["i"] ?? item["index"] ?? item["id"]
                let parsedIndex: Int?
                if let intVal = rawIndex as? Int {
                    parsedIndex = intVal
                } else if let numVal = rawIndex as? NSNumber {
                    parsedIndex = numVal.intValue
                } else if let strVal = rawIndex as? String {
                    parsedIndex = Int(strVal.trimmingCharacters(in: .whitespacesAndNewlines))
                } else {
                    parsedIndex = nil
                }
                guard let idx = parsedIndex, expectedIndices.contains(idx) else { continue }
                let rawText = (item["t"] as? String)
                    ?? (item["text"] as? String)
                    ?? (item["translation"] as? String)
                    ?? (item["zh"] as? String)
                if let text = rawText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                    result[idx] = text
                }
            }
        }

        if let dict = json as? [String: Any] {
            if let arr = (dict["translations"] as? [[String: Any]])
                ?? (dict["lines"] as? [[String: Any]])
                ?? (dict["items"] as? [[String: Any]]) {
                consumeArray(arr)
            } else {
                // Support flat `{"0": "譯文", "1": "譯文"}` map returned by some OpenAI-compatible models.
                for (key, value) in dict {
                    guard let idx = Int(key.trimmingCharacters(in: .whitespacesAndNewlines)),
                          expectedIndices.contains(idx),
                          let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !text.isEmpty else { continue }
                    result[idx] = text
                }
            }
        } else if let arr = json as? [[String: Any]] {
            consumeArray(arr)
        }

        return result.isEmpty ? nil : result
    }

    private static func stripMarkdownCodeFence(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return trimmed }
        var lines = trimmed.components(separatedBy: .newlines)
        if !lines.isEmpty, lines[0].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            lines.removeFirst()
        }
        if let last = lines.last, last.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            lines.removeLast()
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractOutermostJSON(from text: String) -> String? {
        if let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close {
            return String(text[open...close])
        }
        if let open = text.firstIndex(of: "["), let close = text.lastIndex(of: "]"), open < close {
            return String(text[open...close])
        }
        return nil
    }

    private static func trimTrailingSlashes(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }

    private static func extractAPIErrorMessage(from data: Data) -> String {
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = root["error"] as? [String: Any],
           let msg = err["message"] as? String {
            return String(msg.prefix(160))
        }
        let plain = String(decoding: data.prefix(160), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return plain
    }
}
