// Radio/Mixes tab displaying YouTube Music personalized stations, editorial Your Mixes cards, and mood mix shelves.

import BitChordCore
import os
import PlaybackQueue
import SwiftUI
import Theming

private let mixesLog = Logger(subsystem: "com.music.bitchord", category: "Mixes")

/// Radio / Mixes tab (ports `ui/screens/MixesScreen.kt` for iPhone and iPad).
struct MixesScreen: View {
    @Environment(AppModel.self) private var model
    @State private var mixes = MixesModel()
    @State private var availableWidth: CGFloat = 393

    var body: some View {
        let signedIn = mixes.showingDemo || model.accounts.isSignedIn
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !signedIn {
                    SignInBanner { model.router.present(.googleSignIn) }
                } else {
                    content(state: mixes.state)
                }
            }
            .padding(.bottom, 16)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if width > 0 { availableWidth = width }
        }
        .softTopScrollEdge()
        .collectionsListBottomInset()
        .refreshable {
            await mixes.refresh(model.repository, signedIn: model.accounts.isSignedIn)
        }
        .navigationTitle(BrowseStrings.radio)
        .navigationBarTitleDisplayMode(.large)
        .task(id: model.accounts.listenerKey) {
            #if DEBUG
            if BrowseDebugLaunch.take("radio:demoDetail") != nil {
                mixes.loadDemo()
                let demoRelease = BrowseItem(
                    browseId: "VLRDCLAK5uy_kmPRjHDECIcuVwnKsx2Ng7fyNgFKWNJFs",
                    title: "Today's Biggest Hits",
                    subtitle: "Playlist",
                    thumbnailUrl: nil,
                    type: .playlist
                )
                model.router.open(AppRoute.item(demoRelease))
                return
            }
            if BrowseDebugLaunch.take("radio:demoMenu") != nil {
                mixes.loadDemo()
                await Task.yield()
                if let supermix = MixesModel.demoSupermixBrowseItem {
                    model.router.present(.browseActions(supermix))
                }
                return
            }
            if BrowseDebugLaunch.take("radio:demo") != nil {
                mixes.loadDemo()
                return
            }
            #endif
            await mixes.loadIfNeeded(
                model.repository,
                listener: model.accounts.listenerKey,
                signedIn: model.accounts.isSignedIn
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.mixes")
    }

    @ViewBuilder
    private func content(state: LoadState<[KeyedMix]>) -> some View {
        switch state {
        case .loading:
            FeedSkeleton(firstIsHero: false, width: availableWidth)
        case .error(let message):
            BrowseMessage(message: message, actionTitle: L10n.retry) {
                let catalog = model.repository
                let listener = model.accounts.listenerKey
                let signedIn = model.accounts.isSignedIn
                Task { await mixes.load(catalog, listener: listener, signedIn: signedIn) }
            }
        case .success(let items):
            let sections = MixSections.group(items)
            if sections.isEmpty {
                BrowseMessage(message: BrowseStrings.mixesNone)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if !sections.stations.isEmpty {
                        StationGrid(
                            items: sections.stations,
                            availableWidth: availableWidth,
                            onOpen: openItem,
                            onMenu: openMenu
                        )
                    }
                    if !sections.yours.isEmpty {
                        MixesFeatureCarousel(
                            title: BrowseStrings.mixesYours,
                            items: sections.yours,
                            onOpen: openItem,
                            onMenu: openMenu
                        )
                    }
                    ForEach(sections.moods) { mood in
                        HomeShelfRow(
                            shelf: HomeShelf(title: mood.name, items: mood.items),
                            onOpen: openItem,
                            onMenu: openMenu
                        )
                    }
                }
            }
        }
    }

    private func openItem(_ item: ShelfItem) {
        BrowseNavigator(app: model).openCard(item, source: QueueSource(title: BrowseStrings.radio, type: .browse))
    }

    private func openMenu(_ item: ShelfItem) {
        BrowseNavigator(app: model).openCardMenu(item)
    }
}

// MARK: - View Model

@MainActor
@Observable
final class MixesModel {
    private(set) var state: LoadState<[KeyedMix]> = .loading
    private(set) var showingDemo = false
    private var loadedListener: String?
    private var hasLoaded = false
    private var generation = 0

    func loadIfNeeded(_ catalog: BrowseCatalog, listener: String?, signedIn: Bool) async {
        guard !showingDemo else { return }
        guard signedIn else {
            hasLoaded = false
            loadedListener = nil
            state = .success([])
            return
        }
        guard !hasLoaded || loadedListener != listener || state.value == nil else { return }
        await load(catalog, listener: listener, signedIn: signedIn)
    }

    func load(_ catalog: BrowseCatalog, listener: String?, signedIn: Bool) async {
        showingDemo = false
        loadedListener = listener
        guard signedIn else {
            hasLoaded = false
            state = .success([])
            return
        }
        hasLoaded = true
        state = .loading
        await fetch(catalog, preserveExisting: false)
    }

    func refresh(_ catalog: BrowseCatalog, signedIn: Bool) async {
        showingDemo = false
        guard signedIn else {
            hasLoaded = false
            state = .success([])
            return
        }
        let hadContent = state.value != nil
        await Task { await self.fetch(catalog, preserveExisting: hadContent) }.value
    }

    #if DEBUG
    func loadDemo() {
        showingDemo = true
        state = .success(Self.demoMixes)
    }

    static var demoSupermixBrowseItem: BrowseItem? {
        demoMixes.first?.item.shelfBrowseItem
    }

    private static let demoMixes: [KeyedMix] = [
        KeyedMix(
            item: ShelfItem(title: "My Supermix", subtitle: "Playlist • For You", thumbnailUrl: "https://i.ytimg.com/vi/khnokW3Mw24/hqdefault.jpg", videoId: nil, browseId: "VLRDTMAK5uy_kset8DisdE7LSD4TNjU6_9"),
            englishTitle: "My Supermix"
        ),
        KeyedMix(
            item: ShelfItem(title: "Discover Mix", subtitle: "Playlist • New picks", thumbnailUrl: "https://i.ytimg.com/vi/5NV6Rdv1a3I/hqdefault.jpg", videoId: nil, browseId: "VLRDTMAK5uy_l4S_example_discover"),
            englishTitle: "Discover Mix"
        ),
        KeyedMix(
            item: ShelfItem(title: "New Release Mix", subtitle: "Playlist • Updated Fridays", thumbnailUrl: "https://i.ytimg.com/vi/fJ9rUzIMcZQ/hqdefault.jpg", videoId: nil, browseId: "VLRDTMAK5uy_l4S_example_new"),
            englishTitle: "New Release Mix"
        ),
        KeyedMix(
            item: ShelfItem(title: "Replay Mix", subtitle: "Playlist • Your top tracks", thumbnailUrl: "https://i.ytimg.com/vi/JGwWNGJdvx8/hqdefault.jpg", videoId: nil, browseId: "VLRDTMAK5uy_l4S_example_replay"),
            englishTitle: "Replay Mix"
        ),
        KeyedMix(
            item: ShelfItem(title: "Archive Mix", subtitle: "Playlist • Deep cuts", thumbnailUrl: "https://i.ytimg.com/vi/kJQP7kiw5Fk/hqdefault.jpg", videoId: nil, browseId: "VLRDTMAK5uy_l4S_example_archive"),
            englishTitle: "Archive Mix"
        ),
        KeyedMix(
            item: ShelfItem(title: "Liked Music", subtitle: "Auto playlist", thumbnailUrl: "https://i.ytimg.com/vi/OPf0YbXqDm0/hqdefault.jpg", videoId: nil, browseId: "VLLM"),
            englishTitle: "Liked Music"
        ),
        KeyedMix(
            item: ShelfItem(title: "My Mix 1", subtitle: "Daft Punk, Queen, Pharrell Williams", thumbnailUrl: "https://i.ytimg.com/vi/5NV6Rdv1a3I/hqdefault.jpg", videoId: nil, browseId: "VLRDAMPL_mix_1"),
            englishTitle: "My Mix 1"
        ),
        KeyedMix(
            item: ShelfItem(title: "My Mix 2", subtitle: "Ed Sheeran, The Weeknd, Dua Lipa", thumbnailUrl: "https://i.ytimg.com/vi/JGwWNGJdvx8/hqdefault.jpg", videoId: nil, browseId: "VLRDAMPL_mix_2"),
            englishTitle: "My Mix 2"
        ),
        KeyedMix(
            item: ShelfItem(title: "Energy Supermix", subtitle: "Playlist • Upbeat picks", thumbnailUrl: "https://i.ytimg.com/vi/OPf0YbXqDm0/hqdefault.jpg", videoId: nil, browseId: "VLRDTMAK5uy_energy_super"),
            englishTitle: "Energy Supermix"
        ),
        KeyedMix(
            item: ShelfItem(title: "Energy Mix 1", subtitle: "Calvin Harris, Disclosure, Justice", thumbnailUrl: "https://i.ytimg.com/vi/khnokW3Mw24/hqdefault.jpg", videoId: nil, browseId: "VLRDTMAK5uy_energy_1"),
            englishTitle: "Energy Mix 1"
        ),
        KeyedMix(
            item: ShelfItem(title: "Chill Supermix", subtitle: "Playlist • Relaxed vibes", thumbnailUrl: "https://i.ytimg.com/vi/fJ9rUzIMcZQ/hqdefault.jpg", videoId: nil, browseId: "VLRDTMAK5uy_chill_super"),
            englishTitle: "Chill Supermix"
        ),
        KeyedMix(
            item: ShelfItem(title: "Chill Mix 1", subtitle: "Cigarettes After Sex, Bon Iver", thumbnailUrl: "https://i.ytimg.com/vi/kJQP7kiw5Fk/hqdefault.jpg", videoId: nil, browseId: "VLRDTMAK5uy_chill_1"),
            englishTitle: "Chill Mix 1"
        ),
    ]
    #endif

    private func fetch(_ catalog: BrowseCatalog, preserveExisting: Bool) async {
        generation += 1
        let mine = generation
        let next: LoadState<[KeyedMix]>
        do {
            let mixes = try await catalog.mixedForYouKeyed()
            next = .success(mixes)
        } catch is CancellationError {
            return
        } catch {
            mixesLog.error("Mixes fetch failed: \(error.localizedDescription, privacy: .public)")
            if preserveExisting, state.value != nil { return }
            next = .error(BrowseErrorText.friendly(error))
        }
        guard mine == generation else { return }
        if preserveExisting, next.value == nil, state.value != nil { return }
        state = next
    }
}

// MARK: - Layout & Grouping

private enum MixesLayout {
    static let tileSpacing: CGFloat = 12
    static let tileCorner: CGFloat = 12
    static let wideGridWidth: CGFloat = 600
    static let tileBlurArtPixels = 48
    static let tileBlurRadius: CGFloat = 24
    static let tileBlurOverscan: CGFloat = 1.5
    static let tileVeilAlpha = 0.18
    static let tileLogoFraction: CGFloat = 0.42
    static let logoAspect: CGFloat = 730.0 / 484.0
    static let featureCardWidth: CGFloat = 240
    static let featureCorner: CGFloat = 14

    static func stationColumns(for availableWidth: CGFloat) -> Int {
        availableWidth >= wideGridWidth ? 6 : 3
    }
}

struct MoodMixes: Identifiable {
    let id: String
    let name: String
    let items: [ShelfItem]
}

struct MixSections {
    let stations: [ShelfItem]
    let yours: [ShelfItem]
    let moods: [MoodMixes]

    var isEmpty: Bool { stations.isEmpty && yours.isEmpty && moods.isEmpty }

    private static let signatureMixes = [
        "my supermix",
        "discover mix",
        "new release mix",
        "replay mix",
        "archive mix",
        "liked music",
    ]

    static func group(_ mixes: [KeyedMix]) -> MixSections {
        var seen: Set<String> = []
        var unique: [KeyedMix] = []
        for mix in mixes {
            let key = mix.item.browseId ?? mix.item.title
            if seen.insert(key).inserted {
                unique.append(mix)
            }
        }

        var stations: [(rank: Int, item: ShelfItem)] = []
        var yours: [ShelfItem] = []
        var moodOrder: [String] = []
        var moodEnglishNames: [String: String] = [:]
        var moodMembers: [String: [(order: Int, item: ShelfItem, englishTitle: String)]] = [:]

        func addMood(name: String, order: Int, mix: KeyedMix) {
            let key = name.lowercased()
            if moodMembers[key] == nil {
                moodOrder.append(key)
                moodEnglishNames[key] = name
                moodMembers[key] = []
            }
            moodMembers[key]?.append((order, mix.item, mix.englishTitle.trimmingCharacters(in: .whitespacesAndNewlines)))
        }

        for mix in unique {
            let key = mix.englishTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if let rank = signatureMixes.firstIndex(of: key.lowercased()) {
                stations.append((rank, mix.item))
            } else if let supermixName = matchSupermix(key) {
                addMood(name: supermixName, order: 0, mix: mix)
            } else if let numbered = matchNumberedMix(key), numbered.mood.caseInsensitiveCompare("My") != .orderedSame {
                addMood(name: numbered.mood, order: numbered.number, mix: mix)
            } else {
                yours.append(mix.item)
            }
        }

        let orderedStations = stations.sorted { $0.rank < $1.rank }.map(\.item)
        let moods = moodOrder.compactMap { key -> MoodMixes? in
            guard let englishName = moodEnglishNames[key], let rawMembers = moodMembers[key] else { return nil }
            let sorted = rawMembers.sorted { $0.order < $1.order }
            return MoodMixes(
                id: key,
                name: moodHeading(englishName: englishName, members: sorted),
                items: sorted.map(\.item)
            )
        }
        return MixSections(stations: orderedStations, yours: yours, moods: moods)
    }

    private static let supermixRegex = try! NSRegularExpression(pattern: #"^(.+?)\s+supermix$"#, options: [.caseInsensitive])
    private static let numberedMixRegex = try! NSRegularExpression(pattern: #"^(.+?)\s+mix\s*(\d+)$"#, options: [.caseInsensitive])

    private static func matchSupermix(_ title: String) -> String? {
        let range = NSRange(title.startIndex..<title.endIndex, in: title)
        guard let match = supermixRegex.firstMatch(in: title, range: range),
              let capture = Range(match.range(at: 1), in: title) else { return nil }
        return String(title[capture])
    }

    private static func matchNumberedMix(_ title: String) -> (mood: String, number: Int)? {
        let range = NSRange(title.startIndex..<title.endIndex, in: title)
        guard let match = numberedMixRegex.firstMatch(in: title, range: range),
              let moodRange = Range(match.range(at: 1), in: title),
              let numRange = Range(match.range(at: 2), in: title),
              let number = Int(title[numRange]) else { return nil }
        return (String(title[moodRange]), number)
    }

    private static func moodHeading(
        englishName: String,
        members: [(order: Int, item: ShelfItem, englishTitle: String)]
    ) -> String {
        let shownInEnglish = members.allSatisfy {
            $0.item.title.trimmingCharacters(in: .whitespacesAndNewlines) == $0.englishTitle
        }
        if shownInEnglish { return englishName }

        let numbered = members.filter { $0.order > 0 }.map { $0.item.title.trimmingCharacters(in: .whitespacesAndNewlines) }
        let rawHeading: String
        if numbered.count >= 2 {
            rawHeading = numbered.dropFirst().reduce(numbered[0]) { acc, title in
                acc.commonPrefix(with: title)
            }
        } else if let single = numbered.first {
            rawHeading = single
        } else {
            rawHeading = members.first?.item.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }

        var trimmed = rawHeading
        while let last = trimmed.last, !last.isLetter {
            trimmed.removeLast()
        }
        if trimmed.count >= 2 { return trimmed }
        if let firstTitle = members.first?.item.title.trimmingCharacters(in: .whitespacesAndNewlines), !firstTitle.isEmpty {
            return firstTitle
        }
        return englishName
    }
}

// MARK: - Station Tiles

private struct StationGrid: View {
    let items: [ShelfItem]
    let availableWidth: CGFloat
    let onOpen: (ShelfItem) -> Void
    let onMenu: (ShelfItem) -> Void

    var body: some View {
        let columnCount = MixesLayout.stationColumns(for: availableWidth)
        let columns = Array(repeating: GridItem(.flexible(), spacing: MixesLayout.tileSpacing), count: columnCount)
        LazyVGrid(columns: columns, spacing: MixesLayout.tileSpacing) {
            ForEach(IndexedShelfItem.list(items)) { entry in
                StationTile(item: entry.item)
                    .cardGestures(item: entry.item, onOpen: onOpen, onMenu: onMenu)
            }
        }
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.top, 4)
        .padding(.bottom, 26)
    }
}

private struct StationTile: View {
    let item: ShelfItem

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: MixesLayout.tileCorner, style: .continuous)
        Color(.secondarySystemFill)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                BlurredStationArt(raw: item.thumbnailUrl)
            }
            .overlay {
                Color.black.opacity(MixesLayout.tileVeilAlpha)
            }
            .overlay {
                GeometryReader { proxy in
                    let logoWidth = proxy.size.width * MixesLayout.tileLogoFraction
                    let logoHeight = logoWidth / MixesLayout.logoAspect
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        WaveMark(height: logoHeight, tint: .white)
                        Spacer(minLength: 0)
                        Text(item.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.bottom, 9)
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(item.title)
            .accessibilityIdentifier("mixesStationTile")
    }
}

private struct BlurredStationArt: View {
    let url: URL?
    @State private var image: UIImage?
    @State private var loadedURL: URL?

    init(raw: String?) {
        self.url = Artwork.resized(raw, to: MixesLayout.tileBlurArtPixels).flatMap(URL.init(string:))
    }

    var body: some View {
        GeometryReader { proxy in
            if let shown = currentImage {
                Image(uiImage: shown)
                    .resizable()
                    .scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .scaleEffect(MixesLayout.tileBlurOverscan)
                    .blur(radius: MixesLayout.tileBlurRadius, opaque: true)
                    .clipped()
                    .transition(.opacity)
            }
        }
        .task(id: url) {
            guard let url else {
                image = nil
                loadedURL = nil
                return
            }
            if loadedURL == url, image != nil { return }
            let fetched = await ArtworkImageCache.shared.image(for: url, pixels: MixesLayout.tileBlurArtPixels)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                image = fetched
                loadedURL = url
            }
        }
    }

    private var currentImage: UIImage? {
        if let image, loadedURL == url { return image }
        return url.flatMap { ArtworkImageCache.shared.memoryImage(for: $0, pixels: MixesLayout.tileBlurArtPixels) }
    }
}

// MARK: - Editorial Feature Carousel ("Your Mixes")

private struct MixesFeatureCarousel: View {
    let title: String
    let items: [ShelfItem]
    let onOpen: (ShelfItem) -> Void
    let onMenu: (ShelfItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BrowseSectionHeader(title: title)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: BrowseMetrics.cardSpacing) {
                    ForEach(IndexedShelfItem.list(items)) { entry in
                        MixesFeatureCard(item: entry.item)
                            .cardGestures(item: entry.item, onOpen: onOpen, onMenu: onMenu)
                            .prefetchingCovers(after: entry.index, in: items, ahead: 4, pixels: ArtworkSize.header) {
                                [$0.thumbnailUrl]
                            }
                    }
                }
                .padding(.horizontal, BrowseMetrics.gutter)
            }
            .scrollClipDisabled()
        }
        .padding(.bottom, BrowseMetrics.shelfBottom)
    }
}

private struct MixesFeatureCard: View {
    let item: ShelfItem

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: MixesLayout.featureCorner, style: .continuous)
        ArtworkPaletteReader(artwork: item.thumbnailUrl, artPixels: ArtworkSize.header) { palette in
            VStack(alignment: .leading, spacing: 0) {
                Color(.secondarySystemFill)
                    .frame(width: MixesLayout.featureCardWidth, height: MixesLayout.featureCardWidth)
                    .overlay {
                        ArtworkImage(item.thumbnailUrl, pixels: ArtworkSize.header, cornerRadius: 0)
                    }
                    .clipped()
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(BrowseFont.title)
                        .foregroundStyle(palette.onBackground.color)
                        .lineLimit(1)
                    ZStack(alignment: .topLeading) {
                        Text(" \n ")
                            .font(BrowseFont.body)
                            .hidden()
                        Text(ShelfLocalization.cardSubtitle(item.subtitle))
                            .font(BrowseFont.body)
                            .foregroundStyle(palette.onBackgroundVariant.color)
                            .lineLimit(2)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.wash.color)
            }
            .frame(width: MixesLayout.featureCardWidth)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("mixesFeatureCard")
        }
    }
}
