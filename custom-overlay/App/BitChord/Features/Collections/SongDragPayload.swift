import BitChordCore
import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// What dragging a song card carries: the track's public catalogue fields only — never account,
/// session or device data. Dropping it on a playlist card appends the track to that playlist
/// (the existing add path runs the duplicate check).
struct SongDragPayload: Codable, Transferable {
    var videoId: String
    var title: String
    var artist: String
    var thumbnailUrl: String?
    var durationText: String?
    var artistId: String?
    var albumId: String?
    var albumName: String?

    init(song: Song) {
        videoId = song.videoId
        title = song.title
        artist = song.artist
        thumbnailUrl = song.thumbnailUrl
        durationText = song.durationText
        artistId = song.artistId
        albumId = song.albumId
        albumName = song.albumName
    }

    var song: Song {
        Song(videoId: videoId, title: title, artist: artist, thumbnailUrl: thumbnailUrl,
             durationText: durationText, artistId: artistId, albumId: albumId, albumName: albumName)
    }

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .data)
    }
}
