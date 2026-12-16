import BitChordCore
import Foundation

/// Dynamic cloud catalog of verified BitChord lossless audio addons loaded from GitHub Raw
/// (`sources-catalog.json` on `custom-ui-1.3.4`), with automatic offline fallback.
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

    var isUnderMaintenance: Bool {
        let lower = status?.lowercased() ?? ""
        return lower == "maintenance" || lower == "offline"
    }
}

enum ManifestPrecheckError: LocalizedError, Sendable {
    case invalidURL
    case unreachable(String)
    case httpStatus(Int)
    case notValidManifest

    var errorDescription: String? {
        let zh = LanguageBundle.isTraditionalChinese
        switch self {
        case .invalidURL:
            return zh
                ? "無效的外掛網址，請輸入完整的 https:// 網址。"
                : "Invalid addon URL. Please enter a complete https:// address."
        case .unreachable(let reason):
            return zh
                ? "無法連線至該外掛伺服器（\(reason)），已中止新增。"
                : "Could not reach addon server (\(reason)); import aborted."
        case .httpStatus(let code):
            return zh
                ? "該網址回傳 HTTP \(code)，未找到合法的外掛 Manifest JSON，已中止新增。"
                : "Server returned HTTP \(code) with no valid addon Manifest JSON; import aborted."
        case .notValidManifest:
            return zh
                ? "該網址未回傳合法的外掛 Manifest JSON（缺少有效的外掛 id 或支援的搜尋資源），已中止新增。"
                : "URL did not return a valid BitChord addon Manifest JSON; import aborted."
        }
    }
}

enum SourcesCatalogService {
    /// Remote dynamic catalog hosted on the `custom-ui-1.3.4` branch so verified addon endpoints
    /// can be published or rotated without rebuilding the app.
    static let remoteURL = URL(string: "https://raw.githubusercontent.com/lilbenson/BitChord/custom-ui-1.3.4/sources-catalog.json")!

    private static let cacheKey = "bitchord.sources.catalog.cache.v3"
    private static let legacyCacheKeys = [
        "bitchord.sources.catalog.cache.v1",
        "bitchord.sources.catalog.cache.v2",
    ]

    /// Known fictional / non-addon placeholder hosts from earlier drafts that must never appear in
    /// the recommended catalog or remain installed if broken.
    static let placeholderHosts: Set<String> = [
        "example.com",
        "example.org",
        "example.net",
        "dab.yeet.su",
        "monochrome.tf",
        "muzo-data.vercel.app",
    ]

    /// Shipped with zero placeholder/unverified URLs so users never encounter broken built-in
    /// entries ("No manifest at that URL"). Populated dynamically once verified addons are listed
    /// in `sources-catalog.json`.
    static let fallbackEntries: [SourceCatalogEntry] = []

    static func isUsableCatalogURL(_ raw: String) -> Bool {
        let base = normalizedBaseURL(from: raw)
        guard let parsed = URL(string: base),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = parsed.host?.lowercased(),
              !host.isEmpty,
              !placeholderHosts.contains(host),
              !host.hasSuffix(".example.com") else {
            return false
        }
        return true
    }

    /// Loads the latest catalog from GitHub Raw; falls back to cached entries when offline.
    static func load(session: URLSession = BitChordHTTP.session) async -> (entries: [SourceCatalogEntry], fromRemote: Bool) {
        for legacyKey in legacyCacheKeys {
            UserDefaults.standard.removeObject(forKey: legacyKey)
        }
        var request = URLRequest(url: remoteURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 6
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let (data, response) = try? await session.data(for: request),
           let http = response as? HTTPURLResponse,
           (200..<300).contains(http.statusCode),
           let doc = try? JSONDecoder().decode(SourceCatalogDocument.self, from: data) {
            let valid = doc.sources.filter { isUsableCatalogURL($0.url) }
            UserDefaults.standard.set(data, forKey: cacheKey)
            return (valid, true)
        }
        if let cached = UserDefaults.standard.data(forKey: cacheKey),
           let doc = try? JSONDecoder().decode(SourceCatalogDocument.self, from: cached) {
            return (doc.sources.filter { isUsableCatalogURL($0.url) }, false)
        }
        return (fallbackEntries, false)
    }

    /// Strips a trailing `/*.json` manifest filename and trailing slashes so catalog entries match
    /// how `AddonClient.normalizeBase` and `SourceRegistry` store addon base URLs.
    static func normalizedBaseURL(from raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.contains("://"), let slash = trimmed.lastIndex(of: "/") {
            let tail = String(trimmed[trimmed.index(after: slash)...])
            if tail.lowercased().hasSuffix(".json") {
                trimmed = String(trimmed[..<slash])
                while trimmed.hasSuffix("/") { trimmed.removeLast() }
            }
        }
        return trimmed
    }

    /// Strict background pre-flight verification that `rawURL` actually serves a valid BitChord Addon
    /// `/manifest.json` document (HTTP 2xx, valid JSON object containing a non-empty `id` and
    /// supporting `search`, matching `AddonClient.manifest()`).
    static func verifyAddonManifest(
        at rawURL: String,
        session: URLSession = BitChordHTTP.session
    ) async throws -> String {
        let base = normalizedBaseURL(from: rawURL)
        guard !base.isEmpty,
              let parsedBase = URL(string: base),
              let scheme = parsedBase.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = parsedBase.host?.lowercased(), !host.isEmpty,
              !host.hasSuffix(".example.com"),
              host != "example.com",
              let manifestURL = URL(string: base + "/manifest.json") else {
            throw ManifestPrecheckError.invalidURL
        }

        var request = URLRequest(url: manifestURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(BitChordHTTP.UserAgent.addon, forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ManifestPrecheckError.unreachable(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ManifestPrecheckError.httpStatus(http.statusCode)
        }

        let validatedName: String = try await Task.detached(priority: .userInitiated) {
            guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                throw ManifestPrecheckError.notValidManifest
            }

            let id = (object["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = (object["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // `AddonClient.manifest()` strictly requires a non-blank `id`.
            guard !id.isEmpty else {
                throw ManifestPrecheckError.notValidManifest
            }

            // Reject legacy module indexes or non-addon JSON objects that declare `modules` without
            // addon `resources`, or explicitly omit `search` when listing `resources`.
            if object["modules"] != nil && object["resources"] == nil {
                throw ManifestPrecheckError.notValidManifest
            }
            if let resources = object["resources"] as? [String], !resources.isEmpty {
                let hasSearch = resources.contains { $0.caseInsensitiveCompare("search") == .orderedSame }
                if !hasSearch {
                    throw ManifestPrecheckError.notValidManifest
                }
            }

            return name.isEmpty ? id : name
        }.value

        return validatedName
    }
}
