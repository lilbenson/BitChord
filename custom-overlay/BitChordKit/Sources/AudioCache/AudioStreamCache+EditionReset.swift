import Foundation
import BitChordCore

extension AudioStreamCache {
    /// Drops all cached substitute (`#alt…`) and upgraded (`#hifi…`) addon FLAC renditions so
    /// switching between Explicit and Clean lossless edition preferences takes effect immediately
    /// when replaying a track, without erasing YouTube offline cache entries.
    @discardableResult
    public func dropAddonRenditions() async -> Int {
        await readAhead.cancel()
        var dropped = 0
        for key in await store.keys() where key.isSubstitute || key.rendition?.hasPrefix("hifi") == true {
            await store.remove(key)
            await heads.forget(key)
            dropped += 1
        }
        if dropped > 0 {
            TrackLog.d(AudioCacheStore.category, "dropped \(dropped) addon/upgrade cache entries after edition preference change")
        }
        return dropped
    }
}
