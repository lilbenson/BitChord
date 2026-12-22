import Foundation
import BitChordCore

/// YouTube Music search, as the ``YouTubeSource`` needs it. Implemented by the InnerTube module's
/// repository (a songs-filtered search); the app wires it in.
public protocol YouTubeSongSearching: Sendable {
    /// Song rows for `query` (Android: `YtMusicRepository.search(query, SearchFilter.SONGS)`).
    func searchSongs(_ query: String) async throws -> [Song]
}

/// What every source needs from the app, injected once into ``SourceRegistry``.
public struct SourceEnvironment: Sendable {
    /// For addons, JioSaavn and module fetches.
    public var session: URLSession
    public var deviceCodecs: DeviceCodecs
    /// The listener's Dolby Atmos switch (``AppSettings/dolbyAtmos``), read per request.
    public var dolbyAtmosEnabled: @Sendable () async -> Bool
    /// Where converted DASH playlists are written.
    public var manifestFiles: SourceManifestFiles
    /// YouTube's own catalogue and stream resolver. Without them the YouTube source answers nothing
    /// and the resolver's YouTube fallback is left to the caller.
    public var youTubeSearch: YouTubeSongSearching?
    public var youTubeStreams: StreamResolving?
    /// Lightweight canonical (`hl=en`) metadata lookup by YouTube `videoId`, used to pair
    /// translated (`hl=zh-TW`) display names with original English artist/title metadata.
    public var canonicalMetadata: (@Sendable (_ videoId: String) async -> CanonicalTrackInfo?)?
    /// The listener's lossless edition preference (Explicit vs Clean) when a source track does not
    /// state an `[E]` badge or Clean marker, read per request from ``AppSettings``.
    public var losslessEditionPreference: @Sendable () async -> LosslessEditionPreference

    /// Dedicated high-priority `URLSession` exclusively for lossless source search, stream lookup,
    /// and reachability probing — isolated from artwork downloads, lyrics, Canvas clips, and
    /// InnerTube feeds so image/UI bursts never contend with or stall lossless upgrades.
    public static let losslessSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 6.0
        config.timeoutIntervalForResource = 15.0
        config.httpMaximumConnectionsPerHost = 8
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        config.networkServiceType = .responsiveData
        return URLSession(configuration: config)
    }()

    public init(
        session: URLSession = SourceEnvironment.losslessSession,
        deviceCodecs: DeviceCodecs = .shared,
        dolbyAtmosEnabled: @escaping @Sendable () async -> Bool,
        manifestFiles: SourceManifestFiles = .standard,
        youTubeSearch: YouTubeSongSearching? = nil,
        youTubeStreams: StreamResolving? = nil,
        canonicalMetadata: (@Sendable (_ videoId: String) async -> CanonicalTrackInfo?)? = nil,
        losslessEditionPreference: @escaping @Sendable () async -> LosslessEditionPreference = { .explicitFirst }
    ) {
        self.session = session
        self.deviceCodecs = deviceCodecs
        self.dolbyAtmosEnabled = dolbyAtmosEnabled
        self.manifestFiles = manifestFiles
        self.youTubeSearch = youTubeSearch
        self.youTubeStreams = youTubeStreams
        self.canonicalMetadata = canonicalMetadata
        self.losslessEditionPreference = losslessEditionPreference
    }

    /// The app's wiring: dedicated high-priority lossless session, this device's decoders, and `settings.dolbyAtmos`.
    public static func live(
        settings: AppSettings,
        youTubeSearch: YouTubeSongSearching?,
        youTubeStreams: StreamResolving?,
        canonicalMetadata: (@Sendable (_ videoId: String) async -> CanonicalTrackInfo?)? = nil
    ) -> SourceEnvironment {
        SourceEnvironment(
            session: SourceEnvironment.losslessSession,
            dolbyAtmosEnabled: { await settings.dolbyAtmos },
            youTubeSearch: youTubeSearch,
            youTubeStreams: youTubeStreams,
            canonicalMetadata: canonicalMetadata,
            losslessEditionPreference: { await settings.losslessEditionPreference }
        )
    }

    /// Whether an immersive mix is worth asking for and accepting right now: the device can decode
    /// it and the listener wants it. The one gate the addon `?atmos=` hint, the module
    /// `dolbyAtmos` setting, ``ModuleSource/unplayable(_:atmosAllowed:)`` and
    /// ``SourceResolver/preferred(_:target:wantsLossless:atmosWanted:)`` all ask.
    public func atmosWanted() async -> Bool {
        guard deviceCodecs.playsDolbyAtmos else { return false }
        return await dolbyAtmosEnabled()
    }
}
