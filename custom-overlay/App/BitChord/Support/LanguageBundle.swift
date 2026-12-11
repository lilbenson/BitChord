import Foundation
import SwiftUI

/// The language the UI is shown in.
///
/// iOS normally owns the per-app language (Settings › BitChord › Language), and that path
/// keeps working: with no override set, lookups go through the main bundle like any app.
/// Android lets people pick the language inside the app too, so an override is kept in
/// UserDefaults and lookups are redirected to that language's `.lproj` without a relaunch.
enum LanguageBundle {
    /// UserDefaults key holding the chosen localization identifier ("he", "zh-Hans"...); absent = follow the system.
    static let overrideKey = "app_language_override"

    /// Every localization the app ships, in the order the language picker lists them.
    static let supported = ["en", "de", "es", "fr", "he", "hi", "id", "it", "ja", "pl", "pt", "ru", "th", "tr", "vi", "zh-Hans"]

    static var override: String? {
        get { UserDefaults.standard.string(forKey: overrideKey) }
        set {
            if let newValue, supported.contains(newValue) {
                UserDefaults.standard.set(newValue, forKey: overrideKey)
            } else {
                UserDefaults.standard.removeObject(forKey: overrideKey)
            }
        }
    }

    /// Bundle that string lookups should use.
    static var current: Bundle {
        guard let code = override,
              let path = Bundle.main.path(forResource: code, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return .main }
        return bundle
    }

    /// Locale used for number formatting in localized strings.
    static var locale: Locale {
        override.map(Locale.init(identifier:)) ?? .current
    }

    /// Hebrew is the one right-to-left language shipped; SwiftUI mirrors the layout from this.
    static var layoutDirection: LayoutDirection {
        layoutDirection(override: override, preferred: Locale.preferredLanguages)
    }

    /// Judged on the language the strings actually come from (`AppLanguage.current`): a system
    /// language the app doesn't ship, such as Arabic, shows English text and must not mirror it.
    static func layoutDirection(override: String?, preferred: [String]) -> LayoutDirection {
        let code = AppLanguage.current(override: override, preferred: preferred).code
        return Locale.Language(identifier: code).characterDirection == .rightToLeft ? .rightToLeft : .leftToRight
    }

    // MARK: - Lookup with fallback

    private static let missingSentinel = "\u{0}missing\u{0}"

    private static func bundle(for code: String) -> Bundle? {
        Bundle.main.path(forResource: code, ofType: "lproj").flatMap(Bundle.init(path:))
    }

    private static let englishBundle: Bundle? = bundle(for: "en")

    /// Whether the language in use is Traditional Chinese. The catalog ships no zh-Hant
    /// localization at all, so a Traditional Chinese device falls through to English rather
    /// than the Simplified catalog. Traditional Chinese therefore reads the hand-written
    /// table below first for the common strings and falls back to English for the rest.
    /// (If a future catalog adds even one zh-Hant entry, iOS creates a near-empty
    /// zh-Hant.lproj and the primary lookup below starts missing instead of returning
    /// English; the table-first order here keeps that from surfacing bare keys either way.)
    static var isTraditionalChinese: Bool {
        if let override { return override == "zh-Hant" }
        guard let first = Locale.preferredLanguages.first else { return false }
        let language = Locale.Language(identifier: first)
        guard language.languageCode?.identifier == "zh" else { return false }
        let script = language.script?.identifier
        let region = language.region?.identifier
        return script == "Hant" || (script == nil && ["TW", "HK", "MO"].contains(region ?? ""))
    }

    /// A localized string that never surfaces its key. Traditional Chinese reads its table
    /// first (the primary lookup would otherwise return English, the catalog having no
    /// zh-Hant); then the current bundle; then English, for keys a non-English catalog
    /// lacks (the en-only entries read from another .lproj); readable words last.
    static func localized(_ key: String, table: String = "Localizable") -> String {
        if table == "Localizable", isTraditionalChinese, let text = traditionalChinese[key] {
            return text
        }
        let primary = current.localizedString(forKey: key, value: missingSentinel, table: table)
        if primary != missingSentinel { return primary }
        if let englishBundle {
            let english = englishBundle.localizedString(forKey: key, value: missingSentinel, table: table)
            if english != missingSentinel { return english }
        }
        // Last resort: readable words, not an underscore key.
        return key.replacingOccurrences(of: "_", with: " ").capitalized
    }

    /// Common UI strings in Traditional Chinese (Taiwan), for the strings the catalog only
    /// ships in Simplified Chinese or English. Keys not listed here fall back to English.
    private static let traditionalChinese: [String: String] = [
        "account_integrations": "帳號與整合",
        "activity": "活動",
        "add_to_library": "加入音樂庫",
        "add_to_playlist": "新增到播放清單",
        "add_to_playlists_count": "新增到 %1$lld 個播放清單",
        "add_to_queue": "新增到播放佇列",
        "added_to_playlists_notice": "已新增到 %1$lld 個播放清單",
        "after_this_song": "在這首歌之後",
        "album": "專輯",
        "albums": "專輯",
        "animated_cover_art": "動態封面",
        "animated_cover_cellular": "在移動資料下播放動態封面",
        "app_icon": "應用圖示",
        "app_icon_liquid_glass_clear": "Liquid Glass 透明",
        "app_icon_liquid_glass_clear_dark": "Liquid Glass 深色透明",
        "app_icon_liquid_glass_dark": "Liquid Glass 深色",
        "app_icon_monochrome": "單色",
        "app_language": "應用語言",
        "appearance": "外觀",
        "artist": "藝人",
        "artists": "藝人",
        "audio_files_on_device": "裝置上的音訊檔案",
        "audio_output": "Audio output",
        "audio_pipeline": "Audio Pipeline",
        "audio_quality": "音訊品質",
        "auto_empty_offline_subtitle": "Download songs on your phone to listen here",
        "auto_empty_offline_title": "No offline songs",
        "automix": "自動混音 [測試版]",
        "automix_performance": "Automix 效能",
        "back": "返回",
        "back_in_future_version": "將在未來版本中迴歸",
        "blur_unfocused_lyrics": "虛化非焦點歌詞",
        "cancel": "取消",
        "checking": "正在檢查…",
        "clear": "清除",
        "clear_image_cache": "清除圖片快取",
        "clear_search": "清除搜尋",
        "clear_song_cache": "清除歌曲快取",
        "close": "關閉",
        "close_search": "關閉搜尋",
        "connected": "已連線",
        "convert_to_audio": "轉換為音訊",
        "convert_to_video": "轉換為影片",
        "copy_code": "複製程式碼",
        "copy_log": "複製日誌",
        "couldnt_draw_picture": "無法生成圖片",
        "couldnt_load_tracks": "無法載入這些曲目",
        "create_playlist": "建立播放清單",
        "crossfade": "交叉淡入淡出",
        "dark": "深色",
        "delete": "刪除",
        "delete_playlist": "刪除播放清單",
        "direct_source_stream": "直接來源串流",
        "direct_source_stream_always": "永遠",
        "direct_source_stream_always_subtitle": "每首歌最多等 12 秒尋找較高優先級的來源；YouTube 仍為備援。",
        "direct_source_stream_off_subtitle": "每首歌立即從 YouTube 開始播放；較高優先級的來源會在播放中接手。",
        "direct_source_stream_queue_only": "僅限佇列",
        "direct_source_stream_queue_only_subtitle": "佇列中接下來的歌曲會從事先找到的較高優先級來源開始；其他歌曲立即從 YouTube 開始。",
        "direct_source_stream_subtitle": "從較高優先級的來源開始播放；YouTube 仍為備援。",
        "discord": "Discord",
        "discord_button_variables": "{song_name}、{artist_name} 和 {album_name} 會被替換為當前曲目的資訊。",
        "dislike": "不喜歡",
        "dolby_atmos": "杜比全景聲 (Dolby Atmos)",
        "done": "完成",
        "dont_repeat_songs": "本次會話中不重複播放歌曲",
        "download": "下載",
        "download_quality": "下載品質",
        "download_wifi_only": "僅透過 Wi-Fi 下載",
        "downloaded": "已下載",
        "downloaded_playlist": "已下載的播放清單",
        "downloaded_songs": "已下載的歌曲",
        "downloads": "下載",
        "downloads_progress": "下載 · %1$lld%%",
        "drag_to_reorder": "拖動以重新排序",
        "equalizer": "均衡器",
        "equalizer_balance": "Balance",
        "equalizer_contour": "Contour",
        "equalizer_preset": "Preset",
        "equalizer_tilt": "Tilt",
        "equalizer_tone": "Tone",
        "explore": "探索",
        "export_data": "匯出資料",
        "failed": "失敗",
        "first_button": "第一個按鈕",
        "full_screen_cover_art": "全屏封面",
        "got_it": "知道了",
        "hi_res_lossless": "Hi-Res 無損",
        "hide_song_status": "隱藏歌曲狀態",
        "hide_volume_bar": "隱藏音量條",
        "high": "高",
        "high_quality": "高品質",
        "history": "歷史紀錄",
        "home": "首頁",
        "hours_minutes_short": "%1$lld 小時 %2$lld 分鐘",
        "import_data": "匯入資料",
        "in_use": "使用中",
        "instrumental": "純音樂",
        "integrate_spotify_canvas": "設定 Spotify Canvas",
        "keep_diagnostic_log": "保留診斷日誌",
        "keep_diagnostic_log_subtitle": "將 BitChord 的運作記錄寫入此裝置的檔案，協助找出錯誤。關閉時會刪除該檔案。",
        "legacy_mesh_gradient": "經典網格漸變",
        "library": "音樂庫",
        "library_sign_in_description": "登入 Google 帳號即可檢視你喜歡的歌曲、播放清單和 YouTube Music 歷史記錄。",
        "light": "淺色",
        "like": "喜歡",
        "listen_together": "一起聽",
        "listen_together_code": "派對程式碼",
        "listen_together_custom_server": "使用自己的伺服器",
        "listen_together_host": "主持人",
        "listen_together_host_only_notice": "只有主持人可以控制音樂",
        "listen_together_in_party": "派對中 · %1$@",
        "listen_together_jam_unnamed": "一起聽",
        "listen_together_party_size": "派對人數",
        "listen_together_ping": "%1$lld ms",
        "local_music": "本機音樂",
        "local_music_folder": "本機音樂資料夾",
        "lossless": "無損",
        "loudness_normalization": "響度標準化",
        "lyrics_already_in_language": "歌詞已經是%1$@",
        "lyrics_already_romanized": "這些歌詞已經是拉丁字母",
        "lyrics_by": "歌詞來自 %1$@",
        "lyrics_offset": "Lyrics offset",
        "lyrics_saved_with_download": "歌詞已隨此次下載儲存",
        "lyrics_share_description": "你挑選的歌詞行，與封面一起排版成卡片。",
        "lyrics_share_pick_limit": "卡片已滿",
        "lyrics_share_story": "做成限時動態",
        "lyrics_share_story_revert": "回到卡片",
        "lyrics_share_title": "分享歌詞",
        "lyrics_sources": "歌詞來源",
        "minutes_listened": "收聽分鐘數",
        "minutes_short": "%1$lld 分鐘",
        "miscellaneous": "其他",
        "mobile_data": "移動資料",
        "more": "更多",
        "name": "名稱",
        "new_playlist": "新建播放清單",
        "no_lyrics_found": "未找到歌詞",
        "no_playlists_yet": "還沒有播放清單，使用上方的選項建立一個吧。",
        "no_results": "沒有結果",
        "no_tracks_here": "這裡沒有曲目",
        "not_signed_in": "未登入",
        "nothing_downloading": "當前沒有下載任務",
        "nothing_matches": "這裡沒有與“%1$@”匹配的內容",
        "nothing_to_explore": "目前沒有可探索的內容",
        "now_playing": "正在播放",
        "off": "關閉",
        "on_device": "裝置上",
        "on_mobile_data": "使用移動資料時",
        "on_wifi": "使用 Wi-Fi 時",
        "open_album": "開啟專輯",
        "open_artist": "開啟藝人",
        "open_lyrics": "Lyrics",
        "password": "密碼",
        "pause": "暫停",
        "personal_phone": "%1$@ 的 iPhone",
        "pin": "固定",
        "pinned": "已固定",
        "play": "播放",
        "play_next": "下一首播放",
        "play_next_on_swipe": "滑動時下一首播放",
        "playback": "播放",
        "playlist": "播放清單",
        "playlist_name": "播放清單名稱",
        "playlists": "播放清單",
        "prefer_music_only": "Prefer music-only version",
        "previously_played": "先前播放",
        "queue": "播放佇列",
        "recent_search_remove": "從最近搜尋中移除“%1$@”",
        "recent_searches": "最近搜尋",
        "reduce_animation": "減少動畫",
        "reduce_dynamic_blur": "減少動態模糊",
        "remove_from_library": "從音樂庫移除",
        "remove_from_liked": "從喜愛的歌曲中移除",
        "remove_from_queue": "從播放佇列中移除",
        "rename": "重新命名",
        "rename_playlist": "重新命名播放清單",
        "replay": "Replay",
        "replay_subtitle": "你的熱門歌曲、藝人、專輯和流派",
        "retry": "重試",
        "revert_to_original": "還原為原始版本",
        "rich_presence": "Rich Presence",
        "save": "儲存",
        "saved_bang": "已儲存！",
        "saved_to_downloads": "已儲存到 Downloads",
        "saved_to_youtube_music": "已儲存到 YouTube Music",
        "scrobble_primary_artist_only": "僅記錄主要藝人",
        "scrobble_primary_artist_only_subtitle": "當曲目包含多位藝人時，僅使用第一位",
        "scrobbling": "Scrobbling",
        "search": "搜尋",
        "search_empty": "在 YouTube Music 搜尋數百萬首歌曲。",
        "search_hint": "搜尋歌曲、藝人、歌詞等",
        "search_this_folder": "搜尋此資料夾",
        "search_this_list": "搜尋此列表",
        "second_button": "第二個按鈕",
        "seconds_short": "%1$lld 秒",
        "select_all": "全選",
        "selected": "已選擇",
        "settings": "設定",
        "share": "分享",
        "share_diagnostic_log": "分享診斷日誌",
        "share_diagnostic_log_subtitle": "身邊沒有 Mac 時傳送日誌檔案",
        "share_my_replay": "分享我的 Replay",
        "share_your_lyrics": "傳送你的歌詞卡片",
        "shelf_similar_to": "與 %1$@ 類似",
        "shelf_song_item": "歌曲",
        "show_all": "顯示全部",
        "show_nerd_stats": "顯示技術統計資訊",
        "show_queue_history": "顯示佇列歷史紀錄",
        "show_queue_history_subtitle": "在佇列中「正在播放」上方顯示最多 25 首先前播放的歌曲",
        "shuffle": "隨機播放",
        "sign_in": "登入",
        "sign_in_youtube_music": "登入 YouTube Music",
        "sign_out": "退出登入",
        "signed_in": "已登入",
        "skip_silence": "跳過靜音",
        "sleep_timer": "睡眠定時器",
        "smart_version_alignment": "智慧音訊對齊",
        "smb": "SMB",
        "smb_not_configured": "請在“來源”中連線共享",
        "smb_subtitle": "共享資料夾中的音樂",
        "something_went_wrong": "出了點問題",
        "song_added_to_playlist": "已新增到播放清單",
        "song_already_in_playlist": "已在播放清單中",
        "song_cache_limit": "歌曲快取上限",
        "songs": "歌曲",
        "sort_date_added": "新增日期（最新優先）",
        "sort_default": "預設排序",
        "sort_library": "排序",
        "sort_title_ascending": "按字母順序（A 到 Z）",
        "sort_title_descending": "按字母順序（Z 到 A）",
        "source": "來源",
        "sources_subtitle": "音訊的來源及使用順序",
        "spatial_audio": "空間音訊",
        "start_radio": "開啟電臺",
        "status": "狀態",
        "storage": "儲存空間",
        "subscriptions": "訂閱",
        "suggested": "推薦內容",
        "switch_account": "切換帳號",
        "switch_to_grid_view": "切換到網格檢視",
        "switch_to_list_view": "切換到列表檢視",
        "synced_lyrics": "同步歌詞",
        "system": "跟隨系統",
        "test": "測試",
        "testing": "測試中…",
        "theme": "主題",
        "this_phone": "這支 iPhone",
        "top_album": "熱門專輯",
        "top_albums": "熱門專輯",
        "top_artist": "熱門藝人",
        "top_artists": "熱門藝人",
        "top_song": "熱門歌曲",
        "top_songs": "熱門歌曲",
        "translation_language": "Translation language",
        "translation_language_subtitle": "Follows the app language",
        "undo_dislike": "撤銷不喜歡",
        "unknown_artist": "未知藝人",
        "unpin": "取消固定",
        "up_next": "接下來播放",
        "upgrade_quality": "提升音質",
        "upload_to_webdav": "上傳到 WebDAV",
        "username": "使用者名稱",
        "webdav": "WebDAV",
        "webdav_empty": "WebDAV 伺服器上沒有找到音訊檔案。請在設定中檢查 URL。",
        "webdav_not_configured": "請在“來源”中連線伺服器",
        "webdav_subtitle": "你伺服器上的音樂",
        "widget_next": "下一首",
        "wifi": "Wi-Fi",
        "wifi_only_download_refusal": "下載已限制為僅使用 Wi-Fi。請在設定中關閉此項以使用移動資料。",
        "work_out_genres": "推算流派",
        "your_data": "你的資料",
        "your_lyrics_card": "你的歌詞卡片",
        "your_replay": "你的 Replay",
    ]
}
