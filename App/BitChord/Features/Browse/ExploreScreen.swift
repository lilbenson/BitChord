import BitChordCore
import SwiftUI

/// Explore (ports ui/screens/ExploreScreen.kt and its place on the Explore tab in MainActivity.kt).
///
/// The page title, then YouTube Music's Moods & Genres as one deduplicated grid of striped duotone
/// sleeve tiles: solid color stripe on the leading side and luminance-tinted category artwork on the
/// trailing side. Tapping a tile opens its playlists (``MoodGenreScreen``). Pull to refresh.
struct ExploreScreen: View {
    @Environment(AppModel.self) private var model
    @State private var explore = ExploreModel()
    @State private var availableWidth: CGFloat = 393

    var body: some View {
        let state = explore.state
        let columnsCount = ExploreLayout.columns(for: availableWidth)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // One container per state (see HomeScreen: rows of different branches sharing ids
                // in one lazy stack keep drawing the old branch).
                switch state {
                case .loading:
                    ExploreSkeleton(columnsCount: columnsCount)
                case .error(let message):
                    BrowseMessage(message: message, actionTitle: L10n.retry) { reload() }
                case .success(let sections):
                    ExploreGrid(
                        items: deduplicatedItems(from: sections),
                        columnsCount: columnsCount
                    ) { model.router.open(.moodGenre($0)) }
                }
            }
            .padding(.bottom, 16)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
        .softTopScrollEdge()
        .collectionsListBottomInset()
        .refreshable { await explore.refresh(model.repository) }
        #if DEBUG
        .onChange(of: explore.state.value?.first?.items.first) { _, first in
            if let first, BrowseDebugLaunch.take("moodGenre") != nil { model.router.open(.moodGenre(first)) }
        }
        #endif
        .navigationTitle(L10n.explore)
        .navigationBarTitleDisplayMode(.large)
        .task {
            guard !explore.hasLoaded else { return }
            reload()
        }
        // A container: without this the screen identifier lands on every child and hides theirs.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.explore")
    }

    private func reload() {
        let catalog = model.repository
        // Unstructured (Android's viewModelScope), so leaving the tab can't strand the skeleton.
        Task { await explore.load(catalog) }
    }

    private func deduplicatedItems(from sections: [MoodGenreSection]) -> [MoodGenre] {
        var seen: Set<String> = []
        var ordered: [MoodGenre] = []
        for section in sections {
            for item in section.items where seen.insert(item.id).inserted {
                ordered.append(item)
            }
        }
        return ordered
    }
}

private enum ExploreLayout {
    static let spacing: CGFloat = 12
    static let cornerRadius: CGFloat = 18
    static let cardAspect: CGFloat = 1.72
    static let stripeFraction: CGFloat = 0.28
    static let minCardWidth: CGFloat = 220
    static let maxColumns = 6

    static func columns(for availableWidth: CGFloat) -> Int {
        let rowWidth = max(0, availableWidth - BrowseMetrics.gutter * 2)
        let raw = Int((rowWidth + spacing) / (minCardWidth + spacing))
        return min(maxColumns, max(2, raw))
    }
}

/// `ExploreGrid`: unified lazy grid matching Android's flattened Moods & Genres sleeve wall.
private struct ExploreGrid: View {
    let items: [MoodGenre]
    let columnsCount: Int
    let onOpen: (MoodGenre) -> Void

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: ExploreLayout.spacing), count: columnsCount)
        LazyVGrid(columns: columns, spacing: ExploreLayout.spacing) {
            ForEach(items) { item in
                MoodGenreTile(item: item) { onOpen(item) }
            }
        }
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.top, 8)
    }
}

/// `MoodGenreTile`: Android's `MoodGenreSleeve` — solid color stripe on the leading side and
/// luminance-duotone cover artwork filling the trailing portion of the card.
struct MoodGenreTile: View {
    let item: MoodGenre
    let onTap: () -> Void

    var body: some View {
        let tone = MoodTone.make(for: item)
        let shape = RoundedRectangle(cornerRadius: ExploreLayout.cornerRadius, style: .continuous)
        Button(action: onTap) {
            ZStack(alignment: .topLeading) {
                tone.stripe
                    .aspectRatio(ExploreLayout.cardAspect, contentMode: .fit)
                    .overlay {
                        GeometryReader { proxy in
                            let coverWidth = proxy.size.width * (1 - ExploreLayout.stripeFraction)
                            DuotoneCoverImage(
                                artwork: item.thumbnailUrl,
                                placeholder: tone.placeholder,
                                matrix: tone.duotoneMatrix
                            )
                            .frame(width: coverWidth, height: proxy.size.height)
                            .clipped()
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                        }
                    }
                    .overlay {
                        LinearGradient(
                            stops: [
                                .init(color: .black.opacity(0.24), location: 0),
                                .init(color: .clear, location: 0.62)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                Text(item.title)
                    .font(BrowseFont.title.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .shadow(color: .black.opacity(0.35), radius: 3, x: 0, y: 1)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
            }
            .frame(maxWidth: .infinity)
            .clipShape(shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.title)
        .accessibilityIdentifier("moodGenreTile")
    }
}

private struct DuotoneCoverImage: View {
    let url: URL?
    let placeholder: Color
    let matrix: ColorMatrix

    @State private var image: UIImage?
    @State private var loadedURL: URL?

    init(artwork: String?, placeholder: Color, matrix: ColorMatrix) {
        self.url = Artwork.resized(artwork, to: ArtworkSize.row).flatMap(URL.init(string:))
        self.placeholder = placeholder
        self.matrix = matrix
    }

    var body: some View {
        Rectangle()
            .fill(placeholder)
            .overlay {
                if let shown = currentImage {
                    Canvas { context, size in
                        context.addFilter(.colorMatrix(matrix))
                        let imgSize = shown.size
                        let scale = max(size.width / max(imgSize.width, 1), size.height / max(imgSize.height, 1))
                        let drawSize = CGSize(width: imgSize.width * scale, height: imgSize.height * scale)
                        let origin = CGPoint(x: (size.width - drawSize.width) * 0.5, y: (size.height - drawSize.height) * 0.5)
                        context.draw(Image(uiImage: shown), in: CGRect(origin: origin, size: drawSize))
                    }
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
                let fetched = await ArtworkImageCache.shared.image(for: url, pixels: ArtworkSize.row)
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    image = fetched
                    loadedURL = url
                }
            }
    }

    private var currentImage: UIImage? {
        if let image, loadedURL == url { return image }
        return url.flatMap { ArtworkImageCache.shared.memoryImage(for: $0, pixels: ArtworkSize.row) }
    }
}

private struct RGBComponents {
    let r: Double
    let g: Double
    let b: Double

    static let black = RGBComponents(r: 0, g: 0, b: 0)
    static let white = RGBComponents(r: 1, g: 1, b: 1)

    init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    init(rgb: UInt32) {
        self.r = Double((rgb >> 16) & 0xFF) / 255
        self.g = Double((rgb >> 8) & 0xFF) / 255
        self.b = Double(rgb & 0xFF) / 255
    }

    var color: Color { Color(red: r, green: g, blue: b) }

    func lerp(to target: RGBComponents, fraction: Double) -> RGBComponents {
        RGBComponents(
            r: r + (target.r - r) * fraction,
            g: g + (target.g - g) * fraction,
            b: b + (target.b - b) * fraction
        )
    }
}

private struct MoodTone {
    let stripe: Color
    let placeholder: Color
    let duotoneMatrix: ColorMatrix

    static func make(for item: MoodGenre) -> MoodTone {
        let baseRGB = item.stripeColor.map(RGBComponents.init(rgb:))
            ?? RGBComponents(rgb: MoodColor.palette[MoodColor.index(for: item.title)])
        let stripe = baseRGB.lerp(to: .black, fraction: 0.08)
        let shadow = baseRGB.lerp(to: .black, fraction: 0.68)
        let highlight = baseRGB.lerp(to: .white, fraction: 0.32)
        let placeholder = shadow.lerp(to: highlight, fraction: 0.45)

        var matrix = ColorMatrix()
        let rSpan = Float(highlight.r - shadow.r)
        matrix.r1 = rSpan * 0.299
        matrix.r2 = rSpan * 0.587
        matrix.r3 = rSpan * 0.114
        matrix.r4 = 0
        matrix.r5 = Float(shadow.r)

        let gSpan = Float(highlight.g - shadow.g)
        matrix.g1 = gSpan * 0.299
        matrix.g2 = gSpan * 0.587
        matrix.g3 = gSpan * 0.114
        matrix.g4 = 0
        matrix.g5 = Float(shadow.g)

        let bSpan = Float(highlight.b - shadow.b)
        matrix.b1 = bSpan * 0.299
        matrix.b2 = bSpan * 0.587
        matrix.b3 = bSpan * 0.114
        matrix.b4 = 0
        matrix.b5 = Float(shadow.b)

        return MoodTone(stripe: stripe.color, placeholder: placeholder.color, duotoneMatrix: matrix)
    }
}

/// `MoodColor`: muted Android sleeve fallback colors picked by the title's Java `hashCode` when
/// YouTube omits `leftStripeColor`.
enum MoodColor {
    static let palette: [UInt32] = [0xCC6A55, 0xC07A92, 0x9C8AC0, 0x8090C8, 0xD0A060, 0x6A88B0, 0x7AAED0, 0x86B890]

    static func index(for title: String) -> Int {
        Int((javaHashCode(title) & Int32.max) % 8)
    }

    static func color(for title: String) -> Color {
        RGBComponents(rgb: palette[index(for: title)]).color
    }

    /// `String.hashCode()`: s[0]·31^(n-1) + … + s[n-1] over UTF-16 units, wrapping at 32 bits.
    static func javaHashCode(_ text: String) -> Int32 {
        text.utf16.reduce(Int32(0)) { hash, unit in hash &* 31 &+ Int32(unit) }
    }
}

/// `ExploreSkeleton`: six rows of placeholder sleeve cards matching Android's grid columns.
private struct ExploreSkeleton: View {
    let columnsCount: Int

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: ExploreLayout.spacing), count: columnsCount)
        LazyVGrid(columns: columns, spacing: ExploreLayout.spacing) {
            ForEach(0..<(6 * columnsCount), id: \.self) { _ in
                ShimmerBlock(cornerRadius: ExploreLayout.cornerRadius)
                    .aspectRatio(ExploreLayout.cardAspect, contentMode: .fit)
            }
        }
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.top, 8)
        .accessibilityHidden(true)
    }
}
