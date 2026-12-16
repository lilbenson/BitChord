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
        switch self {
        case .invalidURL:
            return "無效的外掛網址，請輸入完整的 https:// 網址。"
        case .unreachable(let reason):
            return "無法連線至該外掛伺服器（\(reason)），已中止新增。"
        case .httpStatus(let code):
            return "該網址回傳 HTTP \(code)，未找到合法的外掛 Manifest JSON，已中止新增。"
        case .notValidManifest:
            return "該網址未回傳合法的外掛 Manifest JSON（缺少有效的外掛識別欄位或格式不符），已中止新增。"
        }
    }
}

enum SourcesCatalogService {
    /// Remote dynamic catalog hosted on the `custom-ui-1.3.4` branch so verified addon endpoints
    /// can be published or rotated without rebuilding the app.
    static let remoteURL = URL(string: "https://raw.githubusercontent.com/lilbenson/BitChord/custom-ui-1.3.4/sources-catalog.json")!

    private static let cacheKey = "bitchord.sources.catalog.cache.v2"

    /// Shipped with zero placeholder/unverified URLs so users never encounter broken built-in
    /// entries ("No manifest at that URL"). Populated dynamically once verified addons are listed
    /// in `sources-catalog.json`.
    static let fallbackEntries: [SourceCatalogEntry] = []

    /// Loads the latest catalog from GitHub Raw; falls back to cached entries when offline.
    static func load(session: URLSession = BitChordHTTP.session) async -> (entries: [SourceCatalogEntry], fromRemote: Bool) {
        var request = URLRequest(url: remoteURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 6
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let (data, response) = try? await session.data(for: request),
           let http = response as? HTTPURLResponse,
           (200..<300).contains(http.statusCode),
           let doc = try? JSONDecoder().decode(SourceCatalogDocument.self, from: data) {
            let valid = doc.sources.filter { entry in
                let trimmed = entry.url.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let parsed = URL(string: trimmed),
                      let scheme = parsed.scheme?.lowercased(),
                      scheme == "http" || scheme == "https",
                      let host = parsed.host, !host.isEmpty else { return false }
                return true
            }
            UserDefaults.standard.set(data, forKey: cacheKey)
            return (valid, true)
        }
        if let cached = UserDefaults.standard.data(forKey: cacheKey),
           let doc = try? JSONDecoder().decode(SourceCatalogDocument.self, from: cached) {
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

    /// Strict pre-flight verification that `rawURL` actually serves a valid BitChord Addon
    /// `/manifest.json` document (HTTP 2xx, valid JSON object containing a non-empty `id` or
    /// `name`, and not an HTML error page or non-addon payload).
    static func verifyAddonManifest(
        at rawURL: String,
        session: URLSession = BitChordHTTP.session
    ) async throws -> String {
        let base = normalizedBaseURL(from: rawURL)
        guard !base.isEmpty,
              let parsedBase = URL(string: base),
              let scheme = parsedBase.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = parsedBase.host, !host.isEmpty,
              let manifestURL = URL(string: base + "/manifest.json") else {
            throw ManifestPrecheckError.invalidURL
        }

        var request = URLRequest(url: manifestURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Accept")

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

        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ManifestPrecheckError.notValidManifest
        }

        let id = (object["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = (object["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !id.isEmpty || !name.isEmpty else {
            throw ManifestPrecheckError.notValidManifest
        }

        // Reject legacy module indexes or non-addon JSON objects that declare `modules` without
        // addon fields, or explicitly omit `search` when listing `resources`.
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
    }
}
