import BitChordCore
import Foundation

/// Dynamic cloud catalog of ready-to-use lossless audio addons loaded from GitHub Raw
/// (`sources-catalog.json` on `custom-ui-1.3.4`), with automatic offline fallback to the last
/// cached copy or the built-in default entries.
struct SourceCatalogDocument: Codable, Sendable {
    var version: Int
    var updatedAt: String?
    var sources: [SourceCatalogEntry]
}

struct SourceCatalogEntry: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var url: String
    var maxQuality: String
    var description: String?
    var status: String?

    /// Display-ready status caption in the app's active language.
    @MainActor
    var localizedStatus: String {
        switch status?.lowercased() {
        case "available", "online", "active":
            return LanguageBundle.isTraditionalChinese ? "可用" : "Available"
        case "beta", "experimental":
            return LanguageBundle.isTraditionalChinese ? "備援／測試" : "Backup / Beta"
        case "limited", "quota":
            return LanguageBundle.isTraditionalChinese ? "每日限額" : "Daily Quota"
        case "maintenance", "offline":
            return LanguageBundle.isTraditionalChinese ? "維護中" : "Maintenance"
        default:
            return LanguageBundle.isTraditionalChinese ? "可用" : "Available"
        }
    }

    /// True when the catalog entry is marked temporarily unavailable.
    var isUnderMaintenance: Bool {
        let lower = status?.lowercased() ?? ""
        return lower == "maintenance" || lower == "offline"
    }
}

enum SourcesCatalogService {
    /// Remote dynamic catalog hosted on the `custom-ui-1.3.4` branch so endpoints can be updated
    /// or rotated without rebuilding the app.
    static let remoteURL = URL(string: "https://raw.githubusercontent.com/lilbenson/BitChord/custom-ui-1.3.4/sources-catalog.json")!

    private static let cacheKey = "bitchord.sources.catalog.cache.v1"

    /// Built-in offline fallback matching the repository's root `sources-catalog.json`.
    static let fallbackEntries: [SourceCatalogEntry] = [
        SourceCatalogEntry(
            id: "muzo-data",
            name: "Muzo Data",
            url: "https://muzo-data.vercel.app",
            maxQuality: "Hi-Res FLAC",
            description: "支援 24-bit Hi-Res FLAC 與 CD 無損串流（每日免費額度）",
            status: "available"
        ),
        SourceCatalogEntry(
            id: "dab-hifi-lossless",
            name: "DAB Hi-Res",
            url: "https://dab.yeet.su",
            maxQuality: "Hi-Res FLAC",
            description: "高解析無損 FLAC 備援來源，主來源額度耗盡時自動切換",
            status: "available"
        ),
        SourceCatalogEntry(
            id: "hifi-monochrome-mirror",
            name: "Monochrome Hi-Fi",
            url: "https://monochrome.tf",
            maxQuality: "CD 無損",
            description: "CD 16-bit/44.1kHz 無損串流備援目錄",
            status: "beta"
        ),
    ]

    /// Loads the latest catalog from GitHub Raw; falls back to the last cached copy or built-in
    /// defaults when offline or unreachable.
    static func load(session: URLSession = BitChordHTTP.session) async -> (entries: [SourceCatalogEntry], fromRemote: Bool) {
        var request = URLRequest(url: remoteURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 6
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let (data, response) = try? await session.data(for: request),
           let http = response as? HTTPURLResponse,
           (200..<300).contains(http.statusCode),
           let doc = try? JSONDecoder().decode(SourceCatalogDocument.self, from: data),
           !doc.sources.isEmpty {
            UserDefaults.standard.set(data, forKey: cacheKey)
            return (doc.sources, true)
        }
        if let cached = UserDefaults.standard.data(forKey: cacheKey),
           let doc = try? JSONDecoder().decode(SourceCatalogDocument.self, from: cached),
           !doc.sources.isEmpty {
            return (doc.sources, false)
        }
        return (fallbackEntries, false)
    }

    /// Strips a trailing `/manifest.json` and trailing slashes so catalog entries match how
    /// `AddonClient` and `SourceRegistry` store addon base URLs.
    static func normalizedBaseURL(from raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.lowercased().hasSuffix("/manifest.json") {
            trimmed = String(trimmed.dropLast("/manifest.json".count))
            while trimmed.hasSuffix("/") { trimmed.removeLast() }
        }
        return trimmed
    }
}
