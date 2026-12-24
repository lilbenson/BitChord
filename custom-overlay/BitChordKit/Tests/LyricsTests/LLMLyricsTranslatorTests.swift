import BitChordCore
import XCTest
@testable import Lyrics

final class LLMLyricsTranslatorTests: XCTestCase {

    func testParsesStrictLineIndexJSONWithoutTimestampDriftOnMissingLines() {
        let raw = """
        {"translations":[
          {"i":0,"t":"握緊我的手"},
          {"i":2,"t":"我會一直陪在你身邊"}
        ]}
        """
        let mapped = LLMLyricsClient.parseIndexedTranslations(raw, expectedIndices: Set([0, 1, 2]))
        XCTAssertNotNil(mapped)
        XCTAssertEqual(mapped?[0], "握緊我的手")
        XCTAssertNil(mapped?[1])
        // Missing index 1 must NOT shift index 2 into slot 1.
        XCTAssertEqual(mapped?[2], "我會一直陪在你身邊")
    }

    func testParsesMarkdownFencedJSONAndBareArrayAndStringKeyMap() {
        let fenced = """
        ```json
        {"translations":[{"i":0,"t":"第一句"},{"i":1,"t":"第二句"}]}
        ```
        """
        XCTAssertEqual(
            LLMLyricsClient.parseIndexedTranslations(fenced, expectedIndices: [0, 1]),
            [0: "第一句", 1: "第二句"]
        )

        let bareArray = #"[{"i":0,"t":"甲"},{"i":1,"t":"乙"}]"#
        XCTAssertEqual(
            LLMLyricsClient.parseIndexedTranslations(bareArray, expectedIndices: [0, 1]),
            [0: "甲", 1: "乙"]
        )

        let flatMap = #"{"0":"甲","1":"乙"}"#
        XCTAssertEqual(
            LLMLyricsClient.parseIndexedTranslations(flatMap, expectedIndices: [0, 1]),
            [0: "甲", 1: "乙"]
        )
    }

    func testPredominantlyChineseSkipsBothTraditionalAndSimplifiedSongs() {
        let tradSlots = [
            LyricsTranslator.TextSlot(lineIndex: 0, background: false, text: "故事的小黃花 從出生那年就飄著", sectionHeader: false),
            LyricsTranslator.TextSlot(lineIndex: 1, background: false, text: "童年的盪鞦韆 隨記憶一直晃到現在", sectionHeader: false),
        ]
        let simpSlots = [
            LyricsTranslator.TextSlot(lineIndex: 0, background: false, text: "故事的小黄花 从出生那年就飘着", sectionHeader: false),
            LyricsTranslator.TextSlot(lineIndex: 1, background: false, text: "童年的荡秋千 随记忆一直晃到现在", sectionHeader: false),
        ]
        let englishSlots = [
            LyricsTranslator.TextSlot(lineIndex: 0, background: false, text: "Hold my hand, everything will be okay", sectionHeader: false),
            LyricsTranslator.TextSlot(lineIndex: 1, background: false, text: "I heard from the heavens that clouds have been grey", sectionHeader: false),
        ]
        let japaneseSlots = [
            LyricsTranslator.TextSlot(lineIndex: 0, background: false, text: "沈むように溶けてゆくように", sectionHeader: false),
            LyricsTranslator.TextSlot(lineIndex: 1, background: false, text: "二人だけの空が広がる夜に", sectionHeader: false),
        ]

        XCTAssertTrue(LyricsTranslator.isPredominantlyChinese(tradSlots))
        XCTAssertTrue(LyricsTranslator.isPredominantlyChinese(simpSlots))
        XCTAssertFalse(LyricsTranslator.isPredominantlyChinese(englishSlots))
        XCTAssertFalse(LyricsTranslator.isPredominantlyChinese(japaneseSlots))
    }

    func testConfigStorePersistsPerProviderAPIKeysInCredentialStore() {
        let suiteName = "BitChord.LLMLyricsConfigStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let creds = InMemoryCredentialStore()
        let store = LLMLyricsConfigStore(defaults: defaults, credentials: creds)

        XCTAssertFalse(store.currentConfig().isConfigured)

        store.save(LLMLyricsConfig(
            enabled: true,
            provider: .gemini,
            apiKey: "AIza-test-gemini",
            baseURL: "",
            model: "gemini-2.5-flash"
        ))
        XCTAssertTrue(store.currentConfig().isConfigured)
        XCTAssertEqual(store.currentConfig().provider, .gemini)
        XCTAssertEqual(store.currentConfig().effectiveModel, "gemini-2.5-flash")
        XCTAssertEqual(try? creds.string(forKey: LLMLyricsProvider.gemini.keychainAccount), "AIza-test-gemini")

        // Switching to OpenAI-compatible keeps Gemini key intact in Keychain.
        store.save(LLMLyricsConfig(
            enabled: true,
            provider: .openAICompatible,
            apiKey: "sk-test-openai",
            baseURL: "https://api.deepseek.com/v1",
            model: "deepseek-chat"
        ))
        XCTAssertEqual(store.currentConfig().provider, .openAICompatible)
        XCTAssertEqual(store.config(for: .gemini).apiKey, "AIza-test-gemini")
        XCTAssertEqual(store.config(for: .openAICompatible).apiKey, "sk-test-openai")
    }

    func testDeduplicateLinesPreservesOrderAndMapsChorusesToAllOriginalIndices() {
        let input: [(Int, String)] = [
            (0, "Hold my hand"),
            (1, "Everything will be okay"),
            (2, "Hold my hand"),
            (3, "  Hold my hand  "),
            (4, "I'll be right here"),
            (5, "Everything will be okay"),
        ]
        let deduped = LLMLyricsClient.deduplicateLines(input)
        XCTAssertEqual(deduped.uniqueIndexedLines.map(\.0), [0, 1, 4])
        XCTAssertEqual(deduped.uniqueIndexedLines.map(\.1), ["Hold my hand", "Everything will be okay", "I'll be right here"])
        XCTAssertEqual(deduped.duplicateGroups[0], [0, 2, 3])
        XCTAssertEqual(deduped.duplicateGroups[1], [1, 5])
        XCTAssertEqual(deduped.duplicateGroups[4], [4])
    }

    func testRebuildPreservesStrictOneToOneIndexMappingWithGapsAndOmittedLines() {
        let original = [
            LyricLine(timeMs: 1_000, text: "Hold my hand"),
            LyricLine(timeMs: 4_000, text: ""), // instrumental gap
            LyricLine(timeMs: 8_000, text: "Everything will be okay"),
            LyricLine(timeMs: 12_000, text: "Hold my hand"),
        ]
        let slots = LyricsTranslator.flatten(original)
        // Simulate AI omitting slot 1 (original row 2) while returning translations for slot 0 and 2.
        let translatedSlots = ["握緊我的手", "", "握緊我的手"]
        let rebuilt = LyricsTranslator.rebuild(original, slots: slots, translated: translatedSlots)

        XCTAssertEqual(rebuilt.count, original.count)
        XCTAssertEqual(rebuilt[0].text, "握緊我的手")
        XCTAssertEqual(rebuilt[0].timeMs, 1_000)
        XCTAssertTrue(rebuilt[1].isGap)
        XCTAssertEqual(rebuilt[1].timeMs, 4_000)
        // Omitted row stays blank instead of shifting row 3 forward.
        XCTAssertEqual(rebuilt[2].text, "")
        XCTAssertEqual(rebuilt[2].timeMs, 8_000)
        XCTAssertEqual(rebuilt[3].text, "握緊我的手")
        XCTAssertEqual(rebuilt[3].timeMs, 12_000)
    }
}
