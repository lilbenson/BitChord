import BitChordCore
import InnerTube
import PlaybackQueue
import SwiftUI

/// High-contrast dark-themed gradient banner rendered on Explore directly below the search bar
/// and above "為你推薦", launching the dedicated Top Charts hub (`ChartsScreen`).
struct ExploreChartsEntryCard: View {
    let onTap: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let zh = LanguageBundle.isTraditionalChinese
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Button {
            Haptics.shared.play(.select)
            onTap()
        } label: {
            ZStack(alignment: .trailing) {
                LinearGradient(
                    stops: [
                        .init(color: Color(red: 0.78, green: 0.11, blue: 0.34), location: 0.0),
                        .init(color: Color(red: 0.34, green: 0.11, blue: 0.44), location: 0.56),
                        .init(color: Color(red: 0.10, green: 0.11, blue: 0.22), location: 1.0),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                // Subtle specular radial glow for high contrast without losing dark-mode coherence.
                RadialGradient(
                    colors: [Color(red: 1.0, green: 0.28, blue: 0.46).opacity(0.32), .clear],
                    center: .topLeading,
                    startRadius: 4,
                    endRadius: 210
                )

                // Decorative translucent chart bars on trailing edge.
                HStack(alignment: .bottom, spacing: 4) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .frame(width: 7, height: 18)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .frame(width: 7, height: 32)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .frame(width: 7, height: 24)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .frame(width: 7, height: 42)
                }
                .foregroundStyle(.white.opacity(0.14))
                .padding(.trailing, 52)
                .padding(.bottom, 10)

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Image(systemName: "chart.bar.fill")
                                .font(.system(size: 11, weight: .bold))
                            Text(zh ? "即時更新" : "LIVE CHARTS")
                                .font(.system(size: 11, weight: .bold))
                                .tracking(0.5)
                        }
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.white.opacity(0.16), in: Capsule(style: .continuous))

                        Text(zh ? "熱門排行榜" : "Top Charts")
                            .font(.system(size: 21, weight: .heavy))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        Text(zh ? "台灣・全球・華語・日韓即時歌曲榜" : "Taiwan · Global · Mandopop · JP & KR")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.82))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(.white.opacity(0.18), in: Circle())
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 15)
            }
            .frame(maxWidth: .infinity)
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(
                    .white.opacity(colorScheme == .dark ? 0.16 : 0.10),
                    lineWidth: 0.75
                )
            )
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.42 : 0.16), radius: 12, y: 4)
            .contentShape(shape)
        }
        .buttonStyle(ChartsEntryButtonStyle())
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(zh ? "熱門排行榜" : "Top Charts")
        .accessibilityIdentifier("explore.chartsEntry")
    }
}

private struct ChartsEntryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.975 : 1.0)
            .animation(.spring(response: 0.24, dampingFraction: 0.8), value: configuration.isPressed)
    }
}

/// Dedicated Top Charts hub page with the 3 sections:
/// 1. 精選排行榜 (台灣週榜、全球週榜)
/// 2. 每日與每週歌曲榜 (台灣 Top 50、全球 Top 50、華語熱門金曲)
/// 3. 日韓與飆升榜 (日本榜、韓國榜、全球飆升榜)
/// Plus a live #1–#5 preview block for quick one-tap lossless playback.
struct ChartsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @State private var selectedPreviewSlot: ChartSlotID = .twWeekly

    private var store: ChartsStore { ChartsStore.shared }

    var body: some View {
        let zh = LanguageBundle.isTraditionalChinese
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if store.isLoading && store.charts.isEmpty {
                    chartsSkeleton
                } else if let error = store.lastError, store.charts.isEmpty {
                    BrowseMessage(message: error, actionTitle: L10n.retry) {
                        Task { await store.loadHubIfNeeded(repository: model.repository, force: true) }
                    }
                } else {
                    ForEach(ChartSectionID.allCases) { section in
                        let items = store.charts(in: section)
                        if !items.isEmpty {
                            chartSection(section, charts: items)
                        }
                    }

                    if let previewChart = activePreviewChart {
                        livePreviewSection(for: previewChart)
                    }
                }
            }
            .padding(.bottom, 20)
        }
        .softTopScrollEdge()
        .tabScrollBottomClearance()
        .refreshable {
            await store.loadHubIfNeeded(repository: model.repository, preferMusicOnly: settings.preferMusicOnly, force: true)
            if let preview = activePreviewChart {
                await store.loadTracks(for: preview, repository: model.repository, preferMusicOnly: settings.preferMusicOnly, force: true)
            }
        }
        .navigationTitle(zh ? "熱門排行榜" : "Top Charts")
        .navigationBarTitleDisplayMode(.large)
        .task(id: settings.preferMusicOnly) {
            await store.loadHubIfNeeded(repository: model.repository, preferMusicOnly: settings.preferMusicOnly)
            if let preview = activePreviewChart {
                await store.loadTracks(for: preview, repository: model.repository, preferMusicOnly: settings.preferMusicOnly)
            }
        }
        .onChange(of: selectedPreviewSlot) { _, _ in
            guard let preview = activePreviewChart else { return }
            Task { await store.loadTracks(for: preview, repository: model.repository, preferMusicOnly: settings.preferMusicOnly) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.charts")
    }

    private var activePreviewChart: ChartDescriptor? {
        if let exact = store.charts.first(where: { $0.id == selectedPreviewSlot }) {
            return exact
        }
        return store.charts.first(where: { $0.section == .featured }) ?? store.charts.first
    }

    private var previewCandidates: [ChartDescriptor] {
        let featured = store.charts(in: .featured)
        return featured.isEmpty ? Array(store.charts.prefix(2)) : featured
    }

    @ViewBuilder
    private func chartSection(_ section: ChartSectionID, charts: [ChartDescriptor]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(section.localizedTitle)
                    .font(BrowseFont.headline)
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
                Text(section.localizedSubtitle)
                    .font(BrowseFont.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, BrowseMetrics.gutter)

            if section == .featured {
                let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(charts) { chart in
                        FeaturedChartCard(chart: chart) {
                            model.router.open(.chartDetail(chart))
                        }
                    }
                }
                .padding(.horizontal, BrowseMetrics.gutter)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: BrowseMetrics.cardSpacing) {
                        ForEach(charts) { chart in
                            CompactChartCard(chart: chart) {
                                model.router.open(.chartDetail(chart))
                            }
                        }
                    }
                    .padding(.horizontal, BrowseMetrics.gutter)
                }
                .scrollClipDisabled()
            }
        }
        .padding(.top, 12)
        .padding(.bottom, 16)
    }

    @ViewBuilder
    private func livePreviewSection(for chart: ChartDescriptor) -> some View {
        let zh = LanguageBundle.isTraditionalChinese
        let tracks = Array((store.tracksBySlot[chart.id] ?? chart.seedTracks).prefix(5))
        let songs = tracks.map(\.song)
        let isBusy = store.loadingSlots.contains(chart.id) && tracks.isEmpty

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Text(zh ? "即時 Top 5 搶先聽" : "Live Top 5")
                    .font(BrowseFont.headline)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Button {
                    model.router.open(.chartDetail(chart))
                } label: {
                    Text(zh ? "完整榜單" : "See All")
                        .font(BrowseFont.title)
                        .foregroundStyle(AppTheme.accentRed)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, BrowseMetrics.gutter)

            if previewCandidates.count > 1 {
                HStack(spacing: 8) {
                    ForEach(previewCandidates) { candidate in
                        let selected = candidate.id == chart.id
                        Button {
                            Haptics.shared.play(.select)
                            selectedPreviewSlot = candidate.id
                        } label: {
                            Text(candidate.title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(selected ? .white : .secondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(selected ? AppTheme.accentRed : Color(.secondarySystemFill))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, BrowseMetrics.gutter)
            }

            if isBusy {
                VStack(spacing: 0) {
                    ForEach(0..<5, id: \.self) { _ in
                        HStack(spacing: 12) {
                            ShimmerBlock(cornerRadius: 6).frame(width: 24, height: 18)
                            ShimmerBlock(cornerRadius: 8).frame(width: 48, height: 48)
                            VStack(alignment: .leading, spacing: 6) {
                                ShimmerBlock(cornerRadius: 4).frame(width: 160, height: 14)
                                ShimmerBlock(cornerRadius: 4).frame(width: 110, height: 12)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, BrowseMetrics.gutter)
                        .padding(.vertical, 8)
                    }
                }
            } else if !tracks.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, entry in
                        ChartTrackRow(rank: entry.rank, song: entry.song) {
                            player.play(
                                songs,
                                startAt: index,
                                source: QueueSource(title: chart.title, type: .explore, id: chart.browseId)
                            )
                        } onMore: {
                            model.router.present(.songActions(entry.song))
                        }
                        if index < tracks.count - 1 {
                            Divider()
                                .padding(.leading, BrowseMetrics.gutter + 36 + 48 + 12)
                        }
                    }
                }
            }
        }
        .padding(.top, 8)
    }

    private var chartsSkeleton: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                ShimmerBlock(cornerRadius: 14).frame(height: 156)
                ShimmerBlock(cornerRadius: 14).frame(height: 156)
            }
            .padding(.horizontal, BrowseMetrics.gutter)

            ForEach(0..<2, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 10) {
                    ShimmerBlock(cornerRadius: 6).frame(width: 150, height: 20)
                        .padding(.horizontal, BrowseMetrics.gutter)
                    HStack(spacing: 12) {
                        ForEach(0..<3, id: \.self) { _ in
                            ShimmerBlock(cornerRadius: 12).frame(width: 150, height: 150)
                        }
                    }
                    .padding(.horizontal, BrowseMetrics.gutter)
                }
            }
        }
        .padding(.top, 12)
        .accessibilityHidden(true)
    }
}

/// Large 2-column card used in "精選排行榜" (台灣週榜 / 全球週榜).
private struct FeaturedChartCard: View {
    let chart: ChartDescriptor
    let onTap: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Button {
            Haptics.shared.play(.select)
            onTap()
        } label: {
            ZStack(alignment: .bottomLeading) {
                LinearGradient(
                    colors: chart.id.gradientColors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                if let thumb = chart.thumbnailUrl {
                    ArtworkImage(thumb, pixels: ArtworkSize.card, cornerRadius: 0)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .opacity(0.42)
                        .clipped()
                }

                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.10), location: 0.0),
                        .init(color: .black.opacity(0.35), location: 0.55),
                        .init(color: .black.opacity(0.84), location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                VStack(alignment: .leading, spacing: 4) {
                    Text(chart.id.regionBadge)
                        .font(.system(size: 10, weight: .heavy))
                        .tracking(0.6)
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.white.opacity(0.18), in: Capsule(style: .continuous))

                    Spacer(minLength: 8)

                    Text(chart.title)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(chart.subtitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(2)
                }
                .padding(14)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 152)
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.75))
            .contentShape(shape)
        }
        .buttonStyle(ChartsEntryButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("chartCard.\(chart.id.rawValue)")
    }
}

/// Square Apple Music–style card used in "每日與每週歌曲榜" and "日韓與飆升榜".
private struct CompactChartCard: View {
    let chart: ChartDescriptor
    let onTap: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button {
            Haptics.shared.play(.select)
            onTap()
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    LinearGradient(
                        colors: chart.id.gradientColors,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )

                    if let thumb = chart.thumbnailUrl {
                        ArtworkImage(thumb, pixels: ArtworkSize.card, cornerRadius: 0)
                            .frame(width: BrowseMetrics.shelfCardWidth, height: BrowseMetrics.shelfCardWidth)
                            .opacity(0.55)
                            .clipped()
                    }

                    LinearGradient(
                        colors: [.clear, .black.opacity(0.72)],
                        startPoint: .center,
                        endPoint: .bottom
                    )

                    VStack(alignment: .leading, spacing: 4) {
                        Text(chart.id.regionBadge)
                            .font(.system(size: 10, weight: .heavy))
                            .tracking(0.6)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.42), in: Capsule(style: .continuous))
                        Spacer()
                        HStack(spacing: 4) {
                            Image(systemName: "chart.line.uptrend.xyaxis")
                                .font(.system(size: 11, weight: .bold))
                            Text(chart.title)
                                .font(.system(size: 14, weight: .bold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.white)
                    }
                    .padding(10)
                }
                .frame(width: BrowseMetrics.shelfCardWidth, height: BrowseMetrics.shelfCardWidth)
                .clipShape(shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))

                Text(chart.title)
                    .font(BrowseFont.title)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .padding(.top, 9)
                Text(chart.subtitle)
                    .font(BrowseFont.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(width: BrowseMetrics.shelfCardWidth, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("chartCard.\(chart.id.rawValue)")
    }
}

/// Dedicated ranked chart detail page showing real-time ranks (#1, #2, #3…), Play/Shuffle pills,
/// and full tap-to-play integration with BitChord's existing lossless playback pipeline.
struct ChartDetailScreen: View {
    let chart: ChartDescriptor

    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings

    private var store: ChartsStore { ChartsStore.shared }

    private var effectiveChart: ChartDescriptor {
        store.charts.first(where: { $0.id == chart.id }) ?? chart
    }

    private var tracks: [InnerTubeParser.RankedChartTrack] {
        store.tracksBySlot[chart.id] ?? effectiveChart.seedTracks
    }

    private var songs: [Song] {
        tracks.map(\.song)
    }

    private var isLoading: Bool {
        store.loadingSlots.contains(chart.id) && tracks.isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                headerBanner

                if isLoading {
                    VStack(spacing: 0) {
                        ForEach(0..<10, id: \.self) { _ in
                            HStack(spacing: 12) {
                                ShimmerBlock(cornerRadius: 6).frame(width: 26, height: 18)
                                ShimmerBlock(cornerRadius: 8).frame(width: 48, height: 48)
                                VStack(alignment: .leading, spacing: 6) {
                                    ShimmerBlock(cornerRadius: 4).frame(width: 180, height: 14)
                                    ShimmerBlock(cornerRadius: 4).frame(width: 120, height: 12)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, BrowseMetrics.gutter)
                            .padding(.vertical, 8)
                        }
                    }
                    .padding(.top, 8)
                } else if tracks.isEmpty {
                    BrowseMessage(
                        message: LanguageBundle.isTraditionalChinese
                            ? "此排行榜目前暫無可用曲目，請稍後再試。"
                            : "No chart tracks available right now.",
                        actionTitle: L10n.retry
                    ) {
                        Task { await store.loadTracks(for: chart, repository: model.repository, force: true) }
                    }
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, entry in
                            ChartTrackRow(rank: entry.rank, song: entry.song) {
                                player.play(
                                    songs,
                                    startAt: index,
                                    source: QueueSource(title: chart.title, type: .explore, id: chart.browseId)
                                )
                            } onMore: {
                                model.router.present(.songActions(entry.song))
                            }
                            if index < tracks.count - 1 {
                                Divider()
                                    .padding(.leading, BrowseMetrics.gutter + 36 + 48 + 12)
                            }
                        }
                    }
                    .padding(.top, 6)
                }
            }
            .padding(.bottom, 20)
        }
        .softTopScrollEdge()
        .tabScrollBottomClearance()
        .refreshable {
            await store.loadTracks(for: effectiveChart, repository: model.repository, preferMusicOnly: settings.preferMusicOnly, force: true)
        }
        .navigationTitle(chart.title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: settings.preferMusicOnly) {
            await store.loadHubIfNeeded(repository: model.repository, preferMusicOnly: settings.preferMusicOnly)
            await store.loadTracks(for: effectiveChart, repository: model.repository, preferMusicOnly: settings.preferMusicOnly)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.chartDetail")
    }

    private var headerBanner: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let coverURL = chart.thumbnailUrl ?? tracks.first?.song.thumbnailUrl
        let zh = LanguageBundle.isTraditionalChinese

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ZStack {
                    LinearGradient(
                        colors: chart.id.gradientColors,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    if let coverURL {
                        ArtworkImage(coverURL, pixels: ArtworkSize.card, cornerRadius: 0)
                            .frame(width: 96, height: 96)
                            .clipped()
                    }
                }
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(.white.opacity(0.16), lineWidth: 0.75)
                )

                VStack(alignment: .leading, spacing: 5) {
                    Text(chart.id.regionBadge)
                        .font(.system(size: 11, weight: .heavy))
                        .tracking(0.6)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.white.opacity(0.18), in: Capsule(style: .continuous))

                    Text(chart.title)
                        .font(.system(size: 22, weight: .heavy))
                        .foregroundStyle(.white)
                        .lineLimit(2)

                    Text(chart.subtitle)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(2)

                    if !tracks.isEmpty {
                        Text(zh ? "共 \(tracks.count) 首上榜歌曲" : "\(tracks.count) ranked tracks")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.70))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !songs.isEmpty {
                HStack(spacing: 10) {
                    Button {
                        Haptics.shared.play(.resume)
                        player.play(
                            songs,
                            startAt: 0,
                            source: QueueSource(title: chart.title, type: .explore, id: chart.browseId)
                        )
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: AppSymbol.play)
                                .font(.system(size: 14, weight: .bold))
                            Text(L10n.play)
                                .font(.system(size: 15, weight: .semibold))
                        }
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        Haptics.shared.play(.resume)
                        player.shufflePlay(
                            songs,
                            source: QueueSource(title: chart.title, type: .explore, id: chart.browseId)
                        )
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: AppSymbol.shuffle)
                                .font(.system(size: 14, weight: .bold))
                            Text(L10n.shuffle)
                                .font(.system(size: 15, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .background(
            LinearGradient(
                colors: chart.id.gradientColors + [Color.black.opacity(0.92)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: shape
        )
        .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.75))
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }
}

/// Ranked song row showing prominent rank number (#1–#3 highlighted in accent red), artwork,
/// title/artist, duration, swipe-to-queue, and `•••` actions sheet.
private struct ChartTrackRow: View {
    let rank: Int
    let song: Song
    let onTap: () -> Void
    let onMore: () -> Void

    @Environment(PlayerController.self) private var player

    var body: some View {
        let isCurrent = player.currentSong?.isSameTrackAs(song) == true
        let isPlaying = isCurrent && player.isPlaying
        let rankColor: Color = rank <= 3 ? AppTheme.accentRed : .secondary

        HStack(spacing: 12) {
            ZStack {
                if isCurrent {
                    Image(systemName: isPlaying ? "waveform" : AppSymbol.play)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(AppTheme.accentRed)
                        .symbolEffect(.variableColor.iterative, isActive: isPlaying)
                } else {
                    Text("\(rank)")
                        .font(.system(size: rank <= 3 ? 17 : 15, weight: rank <= 3 ? .heavy : .semibold).monospacedDigit())
                        .foregroundStyle(rankColor)
                }
            }
            .frame(width: 28, alignment: .center)

            ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: AppTheme.artCorner, preserveAspectRatio: true)
                .frame(width: 48, height: 48)

            VStack(alignment: .leading, spacing: 2) {
                ExplicitSongTitle(
                    song: song,
                    font: AppTheme.Typeface.title,
                    color: isCurrent ? AppTheme.accentRed : .primary
                )
                Text(song.artist)
                    .font(AppTheme.Typeface.bodySmall)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let duration = song.durationText, !duration.isEmpty {
                Text(duration)
                    .font(AppTheme.Typeface.bodySmall.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Button {
                Haptics.shared.play(.tap)
                onMore()
            } label: {
                Image(systemName: AppSymbol.more)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.more)
        }
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.vertical, 6)
        .background(isCurrent ? AppTheme.accentRed.opacity(0.12) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .onLongPressGesture(minimumDuration: 0.4) {
            Haptics.shared.play(.tap)
            onMore()
        }
        .modifier(SwipeToQueue(
            enabled: true,
            onPlayNext: { player.playNext([song]) },
            onAddToQueue: { player.addToQueue([song]) }
        ))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("#\(rank), \(song.title), \(song.artist)")
    }
}
