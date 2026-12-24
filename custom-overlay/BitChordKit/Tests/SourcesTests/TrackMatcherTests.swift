import XCTest
import BitChordCore
@testable import Sources

/// The cross-source matcher: the one piece of the source layer whose failure isn't visible — a bad
/// match doesn't crash, it plays a different recording under the right title. Ported from the
/// matching half of Android's SourcesTest and from TrackIdentityMismatchTest.
final class TrackMatcherTests: XCTestCase {

    private func song(_ title: String, _ artist: String, _ duration: String? = nil) -> Song {
        Song(videoId: "x", title: title, artist: artist, durationText: duration)
    }

    private func matches(_ candidate: Song, _ title: String, _ artist: String, _ durationSec: Int? = nil) -> Bool {
        TrackMatcher.matches(candidate, title: title, artist: artist, durationSec: durationSec)
    }

    func testMatchesTheSameRecordingAcrossDifferingCatalogueTitles() {
        XCTAssertTrue(matches(song("Bohemian Rhapsody (Remastered 2011)", "Queen"), "Bohemian Rhapsody", "Queen"))
        XCTAssertTrue(matches(song("Sunflower", "Post Malone, Swae Lee"), "Sunflower (feat. Swae Lee)", "Post Malone"))
        // Punctuation and case are not identity.
        XCTAssertTrue(matches(song("Don't Stop Me Now", "QUEEN"), "Dont Stop Me Now", "Queen"))
    }

    /// YouTube files the track under its film and credits the lead singer; the catalogue holds the
    /// bare title credited to the duet.
    func testMatchesAFilmCreditAgainstABareCatalogueListing() {
        XCTAssertTrue(matches(song("Paniyon Sa", "Atif Aslam, Tulsi Kumar", "4:07"), "Paniyon Sa (From \"Satyameva Jayate\")", "Atif Aslam", 247))
        XCTAssertTrue(matches(song("Paniyon Sa (From \"Satyameva Jayate\")", "Atif Aslam"), "Paniyon Sa", "Atif Aslam, Tulsi Kumar"))
    }

    func testStripsUploadLabellingFromEitherSide() {
        XCTAssertTrue(matches(song("Tum Hi Ho", "Arijit Singh"), "Tum Hi Ho Full Song", "Arijit Singh"))
        XCTAssertTrue(matches(song("Kesariya", "Arijit Singh"), "Kesariya - Brahmastra | Official Video", "Arijit Singh"))
        // "Artist - Title" uploads: the head is the credit, not the song.
        XCTAssertTrue(matches(song("Believer", "Imagine Dragons"), "Imagine Dragons - Believer", "Imagine Dragons"))
    }

    func testRefusesADifferentSongBySameArtist() {
        XCTAssertFalse(matches(song("The Show Must Go On", "Queen"), "Bohemian Rhapsody", "Queen"))
    }

    func testRefusesACoverByADifferentArtist() {
        XCTAssertFalse(matches(song("Hurt", "Johnny Cash"), "Hurt", "Nine Inch Nails"))
    }

    func testAcceptsASharedArtistWhenCataloguesCreditDifferently() {
        XCTAssertTrue(matches(song("Numb / Encore", "Jay-Z & Linkin Park"), "Numb / Encore", "Linkin Park"))
    }

    /// Composer credit on one side, singer on the other, nothing shared: an exact runtime says they
    /// are one master; the remix and the cover from the same results don't agree on length.
    func testAcceptsAComposerCreditAgainstASingerCreditOnAnExactRuntime() {
        XCTAssertTrue(matches(song("Jhak Maar Ke", "Neeraj Shridhar", "3:53"), "Jhak Maar Ke", "Pritam", 233))
        XCTAssertFalse(matches(song("Jhak Maar Ke", "Leo Lz Mix", "4:01"), "Jhak Maar Ke", "Pritam", 233))
    }

    func testWillNotWaiveTheCreditCheckWithoutARuntimeToBackIt() {
        XCTAssertFalse(matches(song("Jhak Maar Ke", "Neeraj Shridhar"), "Jhak Maar Ke", "Pritam"))
        XCTAssertFalse(matches(song("Jhak Maar Ke", "Neeraj Shridhar", "3:53"), "Jhak Maar Ke", "Pritam", nil))
    }

    func testPrefersACreditedMatchOverARuntimeVouchedOne() {
        let target = TrackMatcher.Target("Jhak Maar Ke", "Pritam, Neeraj Shridhar", durationSec: 233)
        let vouched = song("Jhak Maar Ke", "Some Uploader", "3:53")
        let credited = song("Jhak Maar Ke", "Neeraj Shridhar", "3:53")
        XCTAssertEqual(TrackMatcher.best([vouched, credited], target), credited)
    }

    func testRefusesAnArtistWhoseNameMerelyContainsTheOneAskedFor() {
        XCTAssertFalse(matches(song("No One Knows", "Queens of the Stone Age"), "No One Knows", "Queen"))
    }

    func testRefusesADifferentTakeOfTheSameSong() {
        XCTAssertFalse(matches(song("Shape of You (Acoustic)", "Ed Sheeran"), "Shape of You", "Ed Sheeran"))
        XCTAssertFalse(matches(song("Shape of You", "Ed Sheeran"), "Shape of You (Acoustic)", "Ed Sheeran"))
        XCTAssertFalse(matches(song("Creep (Live)", "Radiohead"), "Creep", "Radiohead"))
        XCTAssertFalse(matches(song("Faded", "Alan Walker"), "Faded (Slowed + Reverb)", "Alan Walker"))
        // A stem carries the right title and artist and is not the song.
        XCTAssertFalse(matches(
            song("Apna Bana Le - Arijit Singh Vocals Only", "Arijit Singh, Sachin-Jigar"),
            "Apna Bana Le (From \"Bhediya\")", "Arijit Singh"
        ))
        XCTAssertFalse(matches(song("Kesariya (Instrumental)", "Arijit Singh"), "Kesariya", "Arijit Singh"))
        // Both sides saying the same thing is still a match.
        XCTAssertTrue(matches(song("Creep (Live)", "Radiohead"), "Creep [Live]", "Radiohead"))
    }

    func testTreatsAnAlbumOrRadioVersionAsThePlainTrack() {
        XCTAssertTrue(matches(song("Africa", "Toto"), "Africa (Album Version)", "Toto"))
        XCTAssertTrue(matches(song("Clocks", "Coldplay"), "Clocks (Radio Edit)", "Coldplay"))
    }

    func testRefusesACandidateWhoseRuntimeIsNowhereNear() {
        XCTAssertFalse(matches(song("Levitating", "Dua Lipa", "1:00:12"), "Levitating", "Dua Lipa", 203))
        XCTAssertTrue(matches(song("Levitating", "Dua Lipa", "3:25"), "Levitating", "Dua Lipa", 203))
    }

    func testFallsBackToTitleAloneWhenNoArtistIsKnown() {
        XCTAssertTrue(matches(song("Clair de Lune", "Debussy"), "Clair de Lune", ""))
        XCTAssertFalse(matches(song("Reverie", "Debussy"), "Clair de Lune", ""))
    }

    func testJackAndJillWithAnAmpersandIsTheSameTitle() {
        XCTAssertTrue(matches(song("Jack & Jill", "Nursery"), "Jack and Jill", "Nursery"))
    }

    // MARK: Choosing between candidates

    func testPicksTheClosestCandidateRatherThanTheFirstAcceptableOne() {
        let target = TrackMatcher.Target("Paniyon Sa", "Atif Aslam", durationSec: 247)
        let wrongLength = song("Paniyon Sa", "Atif Aslam", "4:32")
        let right = song("Paniyon Sa", "Atif Aslam, Tulsi Kumar", "4:06")
        XCTAssertEqual(TrackMatcher.best([wrongLength, right], target), right)
    }

    /// JioSaavn lists these under the same title and artist though they are different recordings.
    func testUsesTheAlbumToSeparateDuplicateJioSaavnRecordings() {
        let target = TrackMatcher.Target("Brown Rang", "Yo Yo Honey Singh", durationSec: 175, album: "International Villager")
        var wanted = song("Brown Rang", "Yo Yo Honey Singh", "2:59")
        wanted.albumName = "International Villager"
        var wrongButCloser = song("Brown Rang", "Yo Yo Honey Singh", "2:54")
        wrongButCloser.albumName = "Chaar Ikke"
        XCTAssertEqual(TrackMatcher.best([wrongButCloser, wanted], target), wanted)
    }

    func testDetectsConflictingReleasesWhenTheRequestedAlbumIsUnknown() {
        let target = TrackMatcher.Target("Brown Rang", "Yo Yo Honey Singh", durationSec: 175)
        var villager = song("Brown Rang", "Yo Yo Honey Singh", "2:59")
        villager.albumName = "International Villager"
        var chaarIkke = song("Brown Rang", "Yo Yo Honey Singh", "2:54")
        chaarIkke.albumName = "Chaar Ikke"
        var deluxe = villager
        deluxe.albumName = "International Villager (Deluxe Edition)"

        XCTAssertTrue(TrackMatcher.hasConflictingAlbums([villager, chaarIkke], target))
        XCTAssertFalse(TrackMatcher.hasConflictingAlbums([villager, deluxe], target))
        var withAlbum = target
        withAlbum.album = "International Villager"
        XCTAssertFalse(TrackMatcher.hasConflictingAlbums([villager, chaarIkke], withAlbum))
    }

    func testUsesTheUniquelyFullestCreditToResolveAJioSaavnReleaseCollision() {
        let target = TrackMatcher.Target("Ek Dil Ek Jaan", "Shivam Pathak", durationSec: 220)
        var original = song("Ek Dil Ek Jaan", "Shivam Pathak, Mujtaba Aziz Naza, Kunal Pandit, Farhan Sabri", "3:40")
        original.albumName = "Padmaavat"
        var compilation = song("Ek Dil Ek Jaan", "Shivam Pathak", "3:39")
        compilation.albumName = "Top 20 - Romantic Songs 2018"
        var fromCompilation = song("Ek Dil Ek Jaan (From Padmaavat)", "Shivam Pathak, Sanjay Leela Bhansali, A.M. Turaz", "3:39")
        fromCompilation.albumName = "Bollywood Magic Mix"
        XCTAssertEqual(TrackMatcher.uniquelyMostCreditedCloseMatch([original, compilation, fromCompilation], target), original)
    }

    func testRetainsJioSaavnRefusalWhenConflictingReleasesTieOnCreditCoverage() {
        let target = TrackMatcher.Target("Mere Bina", "Pritam, Nikhil D'Souza", durationSec: 290)
        var first = song("Mere Bina", "Pritam, Nikhil D'Souza", "4:49")
        first.albumName = "Crook"
        var second = song("Mere Bina", "Pritam, Nikhil D'Souza", "4:51")
        second.albumName = "Sad Love Hits"
        XCTAssertNil(TrackMatcher.uniquelyMostCreditedCloseMatch([first, second], target))
    }

    func testTargetKeepsTheQueuedAlbumIdentity() {
        var queued = song("Brown Rang", "Yo Yo Honey Singh", "2:59")
        queued.albumName = "International Villager"
        queued.isExplicit = true
        let target = TrackMatcher.targetOf(queued)
        XCTAssertEqual(target.album, "International Villager")
        XCTAssertEqual(target.durationSec, 179)
        XCTAssertEqual(target.isExplicit, true)
    }

    func testExplicitYouTubeTrackPrefersUncensoredAndFallsBackToCleanOnlyWhenNeeded() {
        let target = TrackMatcher.Target("Starboy", "The Weeknd", durationSec: 230, album: "Starboy", isExplicit: true)
        var clean = song("Starboy", "The Weeknd", "3:50")
        clean.albumName = "Starboy"
        clean.isExplicit = false
        var uncensored = clean
        uncensored.videoId = "uncensored"
        uncensored.isExplicit = true
        XCTAssertEqual(TrackMatcher.best([clean, uncensored], target), uncensored)
        // Graceful fallback to Clean FLAC when no Explicit edition exists.
        XCTAssertNotNil(TrackMatcher.score(clean, target))
    }

    func testCleanAlbumOrTitlePrefersCleanEditionAndUnmarkedFollowsSettingsPreference() {
        var clean = song("Starboy", "The Weeknd", "3:50")
        clean.videoId = "clean"
        clean.albumName = "Starboy"
        clean.isExplicit = false
        var explicit = song("Starboy", "The Weeknd", "3:50")
        explicit.videoId = "explicit"
        explicit.albumName = "Starboy"
        explicit.isExplicit = true

        // Clean album (`isExplicit: false`) or `(Clean)` title prefers Clean FLAC.
        let cleanAlbumTarget = TrackMatcher.Target("Starboy", "The Weeknd", durationSec: 230, album: "Starboy", isExplicit: false)
        XCTAssertEqual(TrackMatcher.best([explicit, clean], cleanAlbumTarget), clean)

        let cleanTitleTarget = TrackMatcher.Target("Starboy (Clean)", "The Weeknd", durationSec: 230)
        XCTAssertEqual(TrackMatcher.best([explicit, clean], cleanTitleTarget), clean)

        // Unmarked search row (`isExplicit: nil`) follows Settings -> Audio Quality preference.
        let explicitPrefTarget = TrackMatcher.Target("Starboy", "The Weeknd", durationSec: 230, editionPreference: .explicitFirst)
        XCTAssertEqual(TrackMatcher.best([clean, explicit], explicitPrefTarget), explicit)

        let cleanPrefTarget = TrackMatcher.Target("Starboy", "The Weeknd", durationSec: 230, editionPreference: .cleanFirst)
        XCTAssertEqual(TrackMatcher.best([explicit, clean], cleanPrefTarget), clean)
    }

    func testStudioMatchAllows3Point5SecondDurationTolerance() {
        let youtubeAudio = TrackMatcher.Target("Example Song", "Example Artist", durationSec: 202) // 3:22
        let losslessMaster = song("Example Song", "Example Artist", "3:20") // 200 s (2 s diff)
        let losslessMaster3s = song("Example Song", "Example Artist", "3:19") // 199 s (3 s diff)
        XCTAssertTrue(TrackMatcher.isStandardStudioMatch(losslessMaster, youtubeAudio))
        XCTAssertTrue(TrackMatcher.withinSeconds(losslessMaster, youtubeAudio, 3.5))
        XCTAssertTrue(TrackMatcher.withinSeconds(losslessMaster3s, youtubeAudio, 3.5))
        XCTAssertTrue(SourceResolver.sameRecordingAs(200, 202))
        XCTAssertTrue(SourceResolver.sameRecordingAs(199, 202))
        XCTAssertFalse(SourceResolver.sameRecordingAs(198, 202))
    }

    func testUnknownYouTubeExplicitStateDoesNotRejectTheCreditedJioSaavnTrack() {
        let target = TrackMatcher.Target("For A Reason", "Karan Aujla, IKKY", durationSec: 180, isExplicit: nil)
        var wanted = song("For A Reason", "Karan Aujla, IKKY, Ikwinder Sahota, Milan D'Agostini", "3:00")
        wanted.videoId = "vLSaC03b"
        wanted.albumName = "P-POP CULTURE"
        wanted.isExplicit = true
        var remix = song("For A Reason", "Aye Manny", "3:00")
        remix.videoId = "sN24LH3L"
        remix.albumName = "For A Reason (Remix)"
        remix.isExplicit = false
        XCTAssertEqual(TrackMatcher.best([remix, wanted], target), wanted)
        XCTAssertEqual(TrackMatcher.ranked([remix, wanted], target), [wanted])
    }

    func testMissingYouTubeBadgeDoesNotRejectExplicitIReallyDo() {
        let target = TrackMatcher.Target("I Really Do...", "Karan Aujla", durationSec: 193)
        var wanted = song("I Really Do...", "Karan Aujla, IKKY, Ikwinder Sahota, Jamal Europe", "3:13")
        wanted.videoId = "1vja2Ptl"
        wanted.isExplicit = true
        var other = song("I Really Do...", "Arjun Viraat, Shefali Alvares", "3:02")
        other.videoId = "WeCT149y"
        other.isExplicit = false
        XCTAssertEqual(TrackMatcher.best([other, wanted], target), wanted)
    }

    /// YouTube presented the official video as a song row (isVideo false), 211 s against the 179 s
    /// audio; a 3:30 track by other artists must not win on runtime.
    func testUnlabelledMusicVideoTimingCannotMakeAnotherArtistTheBrownRangMatch() {
        let target = TrackMatcher.Target("Brown Rang", "Yo Yo Honey Singh", durationSec: 211, isVideo: false)
        var wantedAudio = song("Brown Rang", "Yo Yo Honey Singh", "2:59")
        wantedAudio.videoId = "vj2tW1iy"
        wantedAudio.albumName = "International Villager"
        var wrongExactRuntime = song("Brown Rang", "Lovely, Jais Rikhi, Love Sagar", "3:30")
        wrongExactRuntime.videoId = "UgOpg53G"
        wrongExactRuntime.albumName = "Brown Rang"
        XCTAssertEqual(TrackMatcher.best([wrongExactRuntime, wantedAudio], target), wantedAudio)
        XCTAssertEqual(TrackMatcher.ranked([wrongExactRuntime, wantedAudio], target), [wantedAudio])
        XCTAssertFalse(TrackMatcher.hasConflictingAlbums([wantedAudio], target))
    }

    func testManualVideoAudioSwitchAcceptsTheOfficialSongDespiteALongVisualIntro() {
        let target = TrackMatcher.Target("Big Dawgs", "Hanumankind, Kalmi", durationSec: 275, isVideo: true)
        var officialAudio = song("Big Dawgs", "Hanumankind, Kalmi", "3:11")
        officialAudio.videoId = "official-audio"
        officialAudio.albumId = "MPREb_official"
        var cover = song("Big Dawgs", "Unrelated Cover Artist", "4:35")
        cover.videoId = "cover"
        XCTAssertNil(TrackMatcher.best([officialAudio, cover], target))
        XCTAssertEqual(TrackMatcher.bestOfficialAudioForVideo([cover, officialAudio], target), officialAudio)
    }

    func testOfficialAudioMatcherRejectsDJMismatchShortSnippetAndNonStudioRecordings() {
        // Bug A: "Wham! - Last Christmas" must NEVER match "DJ Wham Bam".
        let whamTarget = TrackMatcher.Target("Last Christmas", "Wham!", durationSec: 263, isVideo: true)
        var djWham = song("Last Christmas", "DJ Wham Bam", "4:22")
        djWham.videoId = "dj-wham-bam"
        djWham.albumId = "MPREb_fake"
        var realWham = song("Last Christmas", "Wham!", "4:23")
        realWham.videoId = "real-wham"
        realWham.albumId = "MPREb_real"
        XCTAssertNil(TrackMatcher.bestOfficialAudioForVideo([djWham], whamTarget))
        XCTAssertEqual(TrackMatcher.bestOfficialAudioForVideo([djWham, realWham], whamTarget), realWham)
        XCTAssertFalse(matches(djWham, "Last Christmas", "Wham!", 263))

        // Bug B: "Laufey - Winter Wonderland" (2:30 = 150s) must NEVER match a 0:16 snippet (< 45s / < 65%).
        let laufeyTarget = TrackMatcher.Target("Winter Wonderland", "Laufey", durationSec: 150, isVideo: true)
        var teaser = song("Winter Wonderland", "Laufey", "0:16")
        teaser.videoId = "laufey-teaser"
        teaser.albumId = "MPREb_teaser"
        var tooShort = song("Winter Wonderland", "Laufey", "1:30")
        tooShort.videoId = "laufey-90s"
        tooShort.albumId = "MPREb_90s"
        var fullStudio = song("Winter Wonderland", "Laufey", "2:28")
        fullStudio.videoId = "laufey-full"
        fullStudio.albumId = "MPREb_full"
        XCTAssertNil(TrackMatcher.bestOfficialAudioForVideo([teaser, tooShort], laufeyTarget))
        XCTAssertEqual(TrackMatcher.bestOfficialAudioForVideo([teaser, tooShort, fullStudio], laufeyTarget), fullStudio)

        // Gate 1 & 2: Drama/MV promo suffix strips cleanly ("Hey Girl (Netflix影集《影后》片尾曲)" -> "Hey Girl").
        let heyGirlMV = TrackMatcher.Target("Hey Girl (Netflix影集《影后》片尾曲) Official MV [4K]", "9m88", durationSec: 218, isVideo: true)
        var heyGirlSingle = song("Hey Girl", "9m88", "3:36")
        heyGirlSingle.videoId = "hey-girl-single"
        heyGirlSingle.albumId = "MPREb_heygirl"
        XCTAssertEqual(TrackMatcher.bestOfficialAudioForVideo([heyGirlSingle], heyGirlMV), heyGirlSingle)

        // Full artist lineup + LIVE parity: duet LIVE ("蔡依林 X 韋禮安") MUST reject solo studio/live,
        // and ONLY match an official duet LIVE album release with both singers.
        let duetLiveTarget = TrackMatcher.Target("玫瑰少年 (LIVE)", "蔡依林 X 韋禮安", durationSec: 240, isVideo: true)
        var soloStudio = song("玫瑰少年", "蔡依林", "3:55")
        soloStudio.videoId = "jolin-solo-studio"
        soloStudio.albumId = "MPREb_jolin"
        var soloLive = song("玫瑰少年 (Live)", "蔡依林", "4:02")
        soloLive.videoId = "jolin-solo-live"
        soloLive.albumId = "MPREb_jolin_live"
        var duetOfficialLive = song("玫瑰少年 (Live)", "蔡依林, 韋禮安", "4:01")
        duetOfficialLive.videoId = "jolin-weibird-live"
        duetOfficialLive.albumId = "MPREb_duet_live"
        XCTAssertNil(TrackMatcher.bestOfficialAudioForVideo([soloStudio, soloLive], duetLiveTarget))
        XCTAssertEqual(TrackMatcher.bestOfficialAudioForVideo([soloStudio, soloLive, duetOfficialLive], duetLiveTarget), duetOfficialLive)

        // Upper duration guard (> 125% AND > +30 s rejected).
        var wayTooLong = song("Winter Wonderland", "Laufey", "3:25") // 205 s > 150*1.25 (187.5) & > 180
        wayTooLong.videoId = "laufey-long"
        wayTooLong.albumId = "MPREb_long"
        XCTAssertNil(TrackMatcher.bestOfficialAudioForVideo([wayTooLong], laufeyTarget))

        // Hard-blocked TV/variety/cover/DJ channels skip conversion.
        XCTAssertTrue(Song.isHardNonStudioBlock(title: "泡沫 純享版", artist: "湖南衛視芒果TV官方頻道"))
        XCTAssertTrue(Song.isHardNonStudioBlock(title: "Winter Wonderland (Acoustic Cover)", artist: "Someone"))
        XCTAssertTrue(Song.isHardNonStudioBlock(title: "All I Want For Christmas Is You (DJ Remix)", artist: "DJ Club"))
        XCTAssertFalse(Song.isHardNonStudioBlock(title: "Live Forever (Official Video)", artist: "Oasis"))
        XCTAssertNil(TrackMatcher.bestOfficialAudioForVideo([realWham], TrackMatcher.Target("Last Christmas (Live)", "Wham!", durationSec: 263, isVideo: true)))

        // Cross-language artist matching: Mariah Carey <-> 瑪麗亞凱莉 matches via shared artist `browseId`
        // AND via `hl=en` canonical metadata fallback when `browseId` is missing, while duet LIVE
        // ("蔡依林 X 韋禮安") STILL rejects solo "蔡依林" even if primary `artistId` matches!
        let mariahMV = TrackMatcher.Target(
            "All I Want For Christmas Is You (Official Video)",
            "Mariah Carey",
            durationSec: 242,
            isVideo: true,
            videoId: "yXQViqx6GMY",
            artistId: "UC_mariah_carey",
            artistIds: ["UC_mariah_carey"]
        )
        var mariahLocalizedAlbum = song("All I Want For Christmas Is You", "瑪麗亞凱莉", "4:01")
        mariahLocalizedAlbum.videoId = "mariah-album-track"
        mariahLocalizedAlbum.albumId = "MPREb_merry_christmas"
        mariahLocalizedAlbum.artistId = "UC_mariah_carey"
        mariahLocalizedAlbum.artistIds = ["UC_mariah_carey"]
        XCTAssertEqual(TrackMatcher.bestOfficialAudioForVideo([mariahLocalizedAlbum], mariahMV), mariahLocalizedAlbum)

        // Same cross-language match when `artistId` is missing on the MV, resolved via `hl=en` canonical.
        let mariahMVNoId = TrackMatcher.Target("All I Want For Christmas Is You", "Mariah Carey", durationSec: 242, isVideo: true, videoId: "yXQViqx6GMY")
        var mariahLocalizedNoId = mariahLocalizedAlbum
        mariahLocalizedNoId.artistId = nil
        mariahLocalizedNoId.artistIds = nil
        let candCanonicals = [mariahLocalizedNoId.videoId: CanonicalTrackInfo(title: "All I Want For Christmas Is You", artist: "Mariah Carey", durationSeconds: 241)]
        XCTAssertEqual(TrackMatcher.bestOfficialAudioForVideo([mariahLocalizedNoId], mariahMVNoId, candidateCanonicals: candCanonicals), mariahLocalizedNoId)

        // Duet safety with shared primary artistId: 2 singers still cannot match 1 solo artist.
        let duetWithOneId = TrackMatcher.Target("玫瑰少年 (LIVE)", "蔡依林 X 韋禮安", durationSec: 240, isVideo: true, artistId: "UC_jolin", artistIds: ["UC_jolin"])
        var soloLiveWithId = soloLive
        soloLiveWithId.artistId = "UC_jolin"
        soloLiveWithId.artistIds = ["UC_jolin"]
        XCTAssertNil(TrackMatcher.bestOfficialAudioForVideo([soloLiveWithId], duetWithOneId))
    }

    func testHasNothingToOfferWhenNoCandidateIsTheRecording() {
        let target = TrackMatcher.Target("Paniyon Sa", "Atif Aslam")
        XCTAssertNil(TrackMatcher.best([song("Paniyon Sa", "Some Cover Band")], target))
        XCTAssertNil(TrackMatcher.best([], target))
    }

    // MARK: Asking

    func testAsksForTheTitleACatalogueWouldFileTheTrackUnder() {
        let queries = TrackMatcher.queries(
            TrackMatcher.Target("Paniyon Sa (From \"Satyameva Jayate\") | Official Video", "Atif Aslam, Tulsi Kumar")
        )
        XCTAssertEqual(queries, ["paniyon sa atif aslam", "paniyon sa"])
    }

    func testKeepsTheVersionMarkerInTheQuery() {
        XCTAssertEqual(TrackMatcher.queries(TrackMatcher.Target("Shape of You (Acoustic)", "")), ["shape of you acoustic"])
    }

    func testHasNothingToAskForWithoutATitle() {
        XCTAssertTrue(TrackMatcher.queries(TrackMatcher.Target("", "Atif Aslam")).isEmpty)
    }

    // MARK: The mid-track swap guard

    func testOnlySwapsInACopyOfDemonstrablyTheSameLength() {
        let playing = TrackMatcher.Target("Jo Tere Sang", "Jeet Gannguli", durationSec: 306)
        XCTAssertTrue(TrackMatcher.withinSeconds(song("Jo Tere Sang", "x", "5:06"), playing, 2))
        XCTAssertTrue(TrackMatcher.withinSeconds(song("Jo Tere Sang", "x", "5:04"), playing, 2))
        XCTAssertFalse(TrackMatcher.withinSeconds(song("Jo Tere Sang", "x", "5:12"), playing, 2))
        XCTAssertFalse(TrackMatcher.withinSeconds(song("Jo Tere Sang", "x"), playing, 2))
        XCTAssertFalse(TrackMatcher.withinSeconds(song("Jo Tere Sang", "x", "5:06"), TrackMatcher.Target("Jo Tere Sang", "Jeet Gannguli"), 2))
    }

    func testReadsARuntimeOffAQueueRow() {
        XCTAssertEqual(TrackMatcher.secondsOf("3:45"), 225)
        XCTAssertEqual(TrackMatcher.secondsOf("1:02:03"), 3_723)
        XCTAssertNil(TrackMatcher.secondsOf(nil))
        XCTAssertNil(TrackMatcher.secondsOf("live"))
        XCTAssertNil(TrackMatcher.secondsOf("0:00"))
    }

    // MARK: TrackIdentityMismatchTest

    /// A catalogue target of 302 s against a 209 s cached rendition is a different edit; a small
    /// drift or an unknown side is not.
    func testSevereDurationMismatchIsDetectedOnlyPastTheLimit() {
        XCTAssertTrue(TrackMatcher.isSevereMismatch(expectedSec: 302, actualSec: 209))
        XCTAssertFalse(TrackMatcher.isSevereMismatch(expectedSec: 302, actualSec: 296))
        XCTAssertFalse(TrackMatcher.isSevereMismatch(expectedSec: 302, actualSec: 288))
        XCTAssertFalse(TrackMatcher.isSevereMismatch(expectedSec: nil, actualSec: 209))
        XCTAssertFalse(TrackMatcher.isSevereMismatch(expectedSec: 302, actualSec: nil))
    }

    /// The São Paulo regression: a 302 s catalogue track played from a 209 s YouTube video. The
    /// JioSaavn copy agrees with the catalogue runtime, not the video's, and must still match.
    func testSaoPauloRegressionMatchesAgainstTheCatalogueRuntime() {
        let catalogue = TrackMatcher.Target("Sao Paulo", "The Weeknd, Anitta", durationSec: 302)
        let youtubeVideoRuntime = 209
        XCTAssertTrue(TrackMatcher.isSevereMismatch(expectedSec: catalogue.durationSec, actualSec: youtubeVideoRuntime))
        let jioSaavnCandidate = 302
        XCTAssertFalse(SourceResolver.sameRecordingAs(jioSaavnCandidate, youtubeVideoRuntime))
        XCTAssertTrue(SourceResolver.sameRecordingAs(jioSaavnCandidate, catalogue.durationSec))
        XCTAssertTrue(TrackMatcher.withinSeconds(song("Sao Paulo", "The Weeknd, Anitta", "5:02"), catalogue, 2))
    }

    // MARK: Unicode / CJK / MV title noise

    func testQueriesChineseJapaneseKoreanAndEnglishTitlesWithoutCrashing() {
        let chinese = TrackMatcher.queries(TrackMatcher.Target("說好不哭 (Official MV)", "周杰倫"))
        XCTAssertEqual(chinese.first, "說好不哭 周杰倫")
        XCTAssertTrue(chinese.contains("说好不哭 周杰伦"))

        let chineseFullWidth = TrackMatcher.queries(TrackMatcher.Target("晴天【官方完整版】", "周杰倫 Jay Chou"))
        XCTAssertEqual(chineseFullWidth.first, "晴天 周杰倫 jay chou")

        let japanese = TrackMatcher.queries(TrackMatcher.Target("夜に駆ける (Official Music Video)", "YOASOBI"))
        XCTAssertEqual(japanese, ["夜に駆ける yoasobi", "夜に駆ける"])

        let korean = TrackMatcher.queries(TrackMatcher.Target("봄날 (Spring Day) Official MV", "방탄소년단"))
        XCTAssertEqual(korean, ["봄날 방탄소년단", "봄날"])

        let english = TrackMatcher.queries(TrackMatcher.Target("Bye Bye Bye Official Music Video", "*NSYNC"))
        XCTAssertEqual(english, ["bye bye bye *nsync", "bye bye bye"])

        let ideographicSpace = TrackMatcher.queries(TrackMatcher.Target("紅豆\u{3000}動態歌詞", "王菲"))
        XCTAssertEqual(ideographicSpace.first, "紅豆 王菲")
    }

    func testMatchesTraditionalYouTubeTitleAgainstSimplifiedAddonCandidate() {
        let target = TrackMatcher.Target("說好不哭 (Official MV)", "周杰倫", durationSec: 222)
        let candidate = song("说好不哭", "周杰伦", "3:42")
        XCTAssertNotNil(TrackMatcher.score(candidate, target))
        XCTAssertTrue(TrackMatcher.sharesArtist("周杰倫", "周杰伦"))
    }

    // MARK: 3-tier localized artist queries, non-remix filter & cover visual candidate pool

    func testThreeTierQueriesPrioritizeCanonicalEnglishThenOriginalThenPureTitleWithEmptyArtistHint() {
        let target = TrackMatcher.Target(
            "If You Could See Me Now (Official Video)",
            "手創樂團",
            durationSec: 213,
            alternateArtist: "The Script"
        )
        let plan = TrackMatcher.searchQueries(target)
        XCTAssertTrue(TrackMatcher.hasLocalizedArtistWithLatinTitle(title: target.title, artist: target.artist))
        // Tier 1: English canonical artist
        XCTAssertEqual(plan.first?.query, "if you could see me now the script")
        XCTAssertEqual(plan.first?.artistHint, "The Script")
        XCTAssertEqual(plan.first?.isTitleOnly, false)
        // Tier 2: Original localized artist appears before Tier 3 title-only
        let originalIdx = plan.firstIndex { $0.query == "if you could see me now 手創樂團" }
        let titleOnlyIdx = plan.firstIndex { $0.query == "if you could see me now" }
        XCTAssertNotNil(originalIdx)
        XCTAssertNotNil(titleOnlyIdx)
        if let originalIdx, let titleOnlyIdx {
            XCTAssertLessThan(originalIdx, titleOnlyIdx)
            XCTAssertTrue(plan[titleOnlyIdx].isTitleOnly)
            XCTAssertEqual(plan[titleOnlyIdx].artistHint, "")
        }
    }

    func testRejectsDisallowedModificationCandidatesUnlessPresentInTarget() {
        let target = TrackMatcher.Target("If You Could See Me Now", "The Script", durationSec: 213)
        let disallowedTitles = [
            "If You Could See Me Now (Remix)",
            "If You Could See Me Now - Nightcore",
            "If You Could See Me Now (Guitar Cover)",
            "If You Could See Me Now (Acoustic)",
            "If You Could See Me Now (Live)",
            "If You Could See Me Now (Tribute Version)",
            "If You Could See Me Now (Slowed)",
            "If You Could See Me Now (Sped Up)",
            "If You Could See Me Now (Instrumental)",
            "If You Could See Me Now (Karaoke)",
            "If You Could See Me Now (8D Audio)",
            "If You Could See Me Now (Tłumaczenie)",
            "If You Could See Me Now (Official Video)",
        ]
        for badTitle in disallowedTitles {
            let cand = song(badTitle, "The Script", "3:33")
            XCTAssertTrue(TrackMatcher.hasDisallowedModification(candidate: cand, target: target), "Expected rejection for: \(badTitle)")
            XCTAssertNil(TrackMatcher.score(cand, target), "Expected nil score for: \(badTitle)")
        }
        // Clean studio recording passes.
        let studio = song("If You Could See Me Now", "The Script", "3:33")
        XCTAssertFalse(TrackMatcher.hasDisallowedModification(candidate: studio, target: target))
        XCTAssertNotNil(TrackMatcher.score(studio, target))
        // Target that genuinely contains "Live" in its own title is not falsely blocked.
        let liveForeverTarget = TrackMatcher.Target("Live Forever", "Oasis", durationSec: 276)
        let liveForeverCand = song("Live Forever", "Oasis", "4:36")
        XCTAssertFalse(TrackMatcher.hasDisallowedModification(candidate: liveForeverCand, target: liveForeverTarget))
    }

    func testVisualMatchCandidatesKeepsExactTitleCleanTracksWithin5SecondsOrUnstatedDuration() {
        let target = TrackMatcher.Target("If You Could See Me Now", "手創樂團", durationSec: 213)
        var exactStudio = song("If You Could See Me Now", "The Script", "3:35") // +2 s
        exactStudio.videoId = "studio"
        exactStudio.thumbnailUrl = "https://example.com/script.jpg"

        var noDurationStudio = song("If You Could See Me Now", "The Script", nil)
        noDurationStudio.videoId = "nodur"
        noDurationStudio.thumbnailUrl = "https://example.com/script2.jpg"

        var tooFarDuration = song("If You Could See Me Now", "The Script", "3:50") // +17 s
        tooFarDuration.videoId = "far"
        tooFarDuration.thumbnailUrl = "https://example.com/script3.jpg"

        var nightcore = song("If You Could See Me Now (Nightcore)", "Nightcore", "3:33")
        nightcore.videoId = "nc"
        nightcore.thumbnailUrl = "https://example.com/nc.jpg"

        var officialVideo = song("If You Could See Me Now (Official Video)", "The Script", "3:33")
        officialVideo.videoId = "ov"
        officialVideo.thumbnailUrl = "https://example.com/ov.jpg"

        var noThumb = song("If You Could See Me Now", "The Script", "3:33")
        noThumb.videoId = "nothumb"
        noThumb.thumbnailUrl = nil

        let pool = TrackMatcher.visualMatchCandidates(
            [nightcore, officialVideo, tooFarDuration, noThumb, noDurationStudio, exactStudio],
            target: target,
            maxDurationDriftSec: 5
        )
        XCTAssertEqual(pool.map(\.videoId), ["studio", "nodur"])
    }

    func testDurationlessOfficialLosslessIsAcceptedAndOutranksLossyPackagingRows() {
        let target = TrackMatcher.Target("Hold My Hand", "Lady Gaga", durationSec: 225)
        var lossyOfficialAudio = song("Hold My Hand (Official Audio)", "Lady Gaga", "3:45")
        lossyOfficialAudio.videoId = "aac-official-audio"
        lossyOfficialAudio.sourceQuality = .high

        var lossyLyricVideo = song("Hold My Hand (Lyric Video)", "Lady Gaga", "3:45")
        lossyLyricVideo.videoId = "aac-lyric"
        lossyLyricVideo.sourceQuality = .high

        var lossyPlain = song("Hold My Hand", "Lady Gaga", "3:45")
        lossyPlain.videoId = "aac-plain"
        lossyPlain.sourceQuality = .high

        var durationlessFlac = song("Hold My Hand", "Lady Gaga", nil)
        durationlessFlac.videoId = "flac-no-duration"
        durationlessFlac.sourceQuality = .lossless

        var wrongDurationFlac = song("Hold My Hand", "Lady Gaga", "5:30")
        wrongDurationFlac.videoId = "flac-wrong-duration"
        wrongDurationFlac.sourceQuality = .lossless

        XCTAssertTrue(TrackMatcher.hasDisallowedModification(candidate: lossyOfficialAudio, target: target))
        XCTAssertTrue(TrackMatcher.hasDisallowedModification(candidate: lossyLyricVideo, target: target))
        XCTAssertTrue(TrackMatcher.isVerifiedDurationlessLosslessMatch(durationlessFlac, target))
        XCTAssertFalse(TrackMatcher.isVerifiedDurationlessLosslessMatch(lossyPlain, target))
        XCTAssertFalse(TrackMatcher.isVerifiedDurationlessLosslessMatch(wrongDurationFlac, target))
        XCTAssertNotNil(TrackMatcher.score(durationlessFlac, target))

        let ranked = TrackMatcher.ranked([lossyOfficialAudio, lossyLyricVideo, lossyPlain, durationlessFlac], target)
        XCTAssertEqual(ranked.first?.videoId, "flac-no-duration")

        let ordered = SourceResolver.preferred([lossyPlain, durationlessFlac], target: target, wantsLossless: true, atmosWanted: false)
        XCTAssertEqual(ordered.first?.videoId, "flac-no-duration")
    }

    func testVerboseBracketedVersionSuffixFallsBackToCleanMainTitleBeforeTitleOnly() {
        let target = TrackMatcher.Target("I'll Never Love (Extended Version - Radio Edit)", "Lady Gaga", durationSec: 260)
        let plan = TrackMatcher.searchQueries(target)
        let bareWithArtistIdx = plan.firstIndex { $0.query == "ill never love lady gaga" }
        let bareTitleOnlyIdx = plan.firstIndex { $0.query == "ill never love" && $0.isTitleOnly }
        XCTAssertNotNil(bareWithArtistIdx)
        XCTAssertNotNil(bareTitleOnlyIdx)
        if let bareWithArtistIdx, let bareTitleOnlyIdx {
            XCTAssertLessThan(bareWithArtistIdx, bareTitleOnlyIdx)
            XCTAssertEqual(plan[bareWithArtistIdx].titleHint, "I'll Never Love")
            XCTAssertEqual(plan[bareWithArtistIdx].artistHint, "Lady Gaga")
        }
        let cleaned = TrackMatcher.cleanedRetryTarget(target)
        XCTAssertEqual(cleaned?.title, "I'll Never Love")
        let picker = SourceResolver.initialPickerQuery(for: Song(videoId: "x", title: "I'll Never Love (Extended Version - Radio Edit)", artist: "Lady Gaga"))
        XCTAssertEqual(picker, "ill never love Lady Gaga")
    }

    func testLosslessSearchQueriesTryTitleFirstThenArtistFallbackAndAllowUnmarkedDurationless() {
        // Sucker - Jonas Brothers: pure title first, artist second.
        let sucker = TrackMatcher.Target("Sucker", "Jonas Brothers", durationSec: 181)
        let suckerPlan = TrackMatcher.losslessSearchQueries(sucker)
        XCTAssertEqual(suckerPlan.map(\.query), ["sucker", "sucker jonas brothers"])
        XCTAssertTrue(suckerPlan[0].isTitleOnly)
        XCTAssertFalse(suckerPlan[1].isTitleOnly)

        // Durationless row with unmarked `sourceQuality == nil` (e.g. addon only sends bitDepth/sampleRate)
        // is accepted, while explicitly lossy `.high` is still rejected.
        var unmarked = song("Sucker", "Jonas Brothers", nil)
        unmarked.sourceQuality = nil
        XCTAssertTrue(TrackMatcher.isVerifiedDurationlessLosslessMatch(unmarked, sucker))
        var lossy = song("Sucker", "Jonas Brothers", nil)
        lossy.sourceQuality = .high
        XCTAssertFalse(TrackMatcher.isVerifiedDurationlessLosslessMatch(lossy, sucker))

        // MONTERO (Call Me By Your Name) - Lil Nas X: clean title first, clean title + artist second.
        let montero = TrackMatcher.Target("MONTERO (Call Me By Your Name)", "Lil Nas X", durationSec: 138)
        let monteroPlan = TrackMatcher.losslessSearchQueries(montero)
        XCTAssertEqual(monteroPlan.map(\.query), ["montero", "montero lil nas x"])

        // Body Party - 席亞拉 (English title + CJK artist): title first, NO redundant Simplified CJK artist query.
        let bodyParty = TrackMatcher.Target("Body Party", "席亞拉", durationSec: 234)
        let bodyPartyPlan = TrackMatcher.losslessSearchQueries(bodyParty)
        XCTAssertEqual(bodyPartyPlan.map(\.query), ["body party", "body party 席亞拉"])
        XCTAssertFalse(bodyPartyPlan.contains { $0.query.contains("席亚拉") })
    }
}
