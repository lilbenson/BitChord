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
    static let supported = ["en", "de", "es", "fr", "he", "hi", "id", "it", "ja", "pl", "pt", "ru", "th", "tr", "vi", "zh-Hans", "zh-Hant"]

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
    /// first and falls back directly to English when a key is not yet translated (avoiding a
    /// wrong-script Simplified Chinese fallback); all other languages read the active `.lproj`.
    static func localized(_ key: String, table: String = "Localizable") -> String {
        if isTraditionalChinese {
            if let text = traditionalChinese[key] { return text }
            if let englishBundle {
                let english = englishBundle.localizedString(forKey: key, value: missingSentinel, table: table)
                if english != missingSentinel { return english }
            }
            return key.replacingOccurrences(of: "_", with: " ").capitalized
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

    /// UI strings in Taiwan Traditional Chinese (zh-Hant / zh-TW). Keys not listed here fall back to English.
    private static let traditionalChinese: [String: String] = [
        "about_album": "關於這張專輯",
        "about_artist": "關於藝人",
        "account_integrations": "帳號與整合",
        "accounts": "帳號",
        "activity": "活動",
        "add_to_library": "加入音樂庫",
        "add_to_playlist": "加入播放清單",
        "add_to_playlists_count": "加入 %1$lld 個播放清單",
        "add_to_queue": "加入播放佇列",
        "added_to_playlists_notice": "已加入 %1$lld 個播放清單",
        "advanced_options": "進階與實驗性選項",
        "after_this_song": "在這首歌之後",
        "album": "專輯",
        "albums": "專輯",
        "animated_cover_art": "動態封面",
        "animated_cover_art_subtitle": "在有支援的作品上播放循環動態封面影片",
        "animated_cover_cellular": "使用行動網路時播放動態封面",
        "app_icon": "App 圖示",
        "app_icon_default": "預設",
        "app_icon_liquid_glass_clear": "Liquid Glass 透明",
        "app_icon_liquid_glass_clear_dark": "Liquid Glass 深色透明",
        "app_icon_liquid_glass_dark": "Liquid Glass 深色",
        "app_icon_monochrome": "單色",
        "app_language": "App 語言",
        "app_language_description": "選擇 BitChord 顯示的介面語言。",
        "appearance": "外觀",
        "artist": "藝人",
        "artists": "藝人",
        "audio_files_on_device": "裝置上的音訊檔案",
        "audio_output": "音訊輸出",
        "audio_pipeline": "音訊管線",
        "audio_quality": "音質",
        "audio_quality_connection": "使用 %1$@ 時",
        "auto_empty_offline_subtitle": "在手機上下載歌曲即可在此離線收聽",
        "auto_empty_offline_title": "沒有離線歌曲",
        "automix": "自動混音 [測試版]",
        "automix_disabled_subtitle": "自動計算並銜接歌曲過場（無需滑桿）；較舊裝置效能可能有所差異",
        "automix_enabled_subtitle": "依曲目節拍自動混音過場；若裝置發熱或耗電可將此關閉",
        "automix_mode_balanced": "平衡",
        "automix_mode_balanced_subtitle": "2 執行緒 · 推薦的速度、發熱與電量平衡",
        "automix_mode_efficient": "省電",
        "automix_mode_efficient_subtitle": "1 執行緒 · 最低發熱與耗電 · 分析時間較長",
        "automix_mode_performance": "效能優先",
        "automix_mode_performance_subtitle": "4 執行緒 · 最快分析速度 · 較高發熱與耗電",
        "automix_performance": "Automix 效能",
        "automix_performance_subtitle": "設定背景音訊分析可使用的 CPU 資源",
        "automix_performance_warning": "較高效能可加快分析速度，但可能會增加耗電量並讓手機變熱。",
        "autoplay": "自動播放",
        "autoplay_off": "自動播放已關閉",
        "autoplay_on": "自動播放已開啟",
        "back": "返回",
        "back_in_future_version": "將在未來版本回歸",
        "blocking": "同步阻擋",
        "blur_unfocused_lyrics": "模糊非焦點歌詞",
        "blur_unfocused_lyrics_subtitle": "讓視覺焦點集中在目前演唱的歌詞行",
        "cancel": "取消",
        "checking": "正在檢查…",
        "chinese": "簡體中文",
        "choose_file": "選擇檔案",
        "clear": "清除",
        "clear_image_cache": "清除圖片快取",
        "clear_image_cache_subtitle": "釋放專輯封面圖片佔用的空間",
        "clear_search": "清除搜尋",
        "clear_song_cache": "清除歌曲快取",
        "clear_song_cache_subtitle": "釋放已快取音訊檔案佔用的空間",
        "close": "關閉",
        "close_lyrics": "關閉歌詞",
        "close_search": "關閉搜尋",
        "connected": "已連線",
        "convert_to_audio": "切換為音訊",
        "convert_to_video": "切換為影片",
        "copy_code": "複製代碼",
        "copy_log": "複製日誌",
        "couldnt_draw_picture": "無法產生圖片",
        "couldnt_load_tracks": "無法載入曲目",
        "create_playlist": "建立播放清單",
        "crossfade": "交叉淡入淡出",
        "crossfade_subtitle": "平滑銜接上一首與下一首曲目",
        "dark": "深色",
        "delete": "刪除",
        "delete_playlist": "刪除播放清單",
        "direct_source_stream": "直接來源串流",
        "direct_source_stream_always": "永遠",
        "direct_source_stream_always_subtitle": "每首歌最多等待 12 秒尋找較高優先順序的來源；YouTube 仍作為備援。",
        "direct_source_stream_off_subtitle": "每首歌立即從 YouTube 開始播放；較高優先順序的來源會在播放中接手。",
        "direct_source_stream_queue_only": "僅限佇列",
        "direct_source_stream_queue_only_subtitle": "佇列中接下來的歌曲會從預先找到的高優先順序來源開始；其他歌曲立即從 YouTube 播放。",
        "direct_source_stream_subtitle": "優先從較高優先順序的來源開始播放；YouTube 仍作為備援。",
        "discord": "Discord",
        "discord_button_variables": "{song_name}、{artist_name} 和 {album_name} 會替換為目前播放曲目的資訊。",
        "dislike": "不喜歡",
        "dolby_atmos": "杜比全景聲 (Dolby Atmos)",
        "dolby_atmos_subtitle": "曲目有支援時優先播放更身歷其境的環繞音效版本",
        "dolby_atmos_unavailable": "此裝置不支援 Atmos 解碼，歌曲將以一般版本播放",
        "done": "完成",
        "dont_repeat_songs": "本次階段不重複播放歌曲",
        "dont_repeat_songs_subtitle": "自動播放不會推薦本次已播放或推薦過的歌曲",
        "download": "下載",
        "download_quality": "下載音質",
        "download_quality_dialog_subtitle": "適用於儲存在此裝置上的離線檔案",
        "download_quality_subtitle": "每首約 %1$@（不限網路類型）",
        "download_wifi_only": "僅透過 Wi-Fi 下載",
        "downloaded": "已下載",
        "downloaded_playlist": "已下載的播放清單",
        "downloaded_playlist_empty": "此已下載的播放清單目前沒有歌曲",
        "downloaded_songs": "已下載的歌曲",
        "downloads": "下載項目",
        "downloads_progress": "下載中 · %1$lld%%",
        "drag_to_reorder": "拖曳以重新排序",
        "english": "English",
        "equalizer": "等化器",
        "equalizer_balance": "左右平衡",
        "equalizer_contour": "響度輪廓",
        "equalizer_preset": "預設",
        "equalizer_subtitle": "音色、七段頻率與左右平衡",
        "equalizer_tilt": "傾斜",
        "equalizer_tone": "音色",
        "explore": "探索",
        "export_data": "匯出資料",
        "export_data_subtitle": "將設定與收聽紀錄匯出為單一 JSON 檔案",
        "failed": "失敗",
        "first_button": "第一個按鈕",
        "french": "法文",
        "full_screen_cover_art": "全螢幕封面",
        "full_screen_cover_art_subtitle": "讓播放器封面延伸至螢幕邊緣，取代方形封面",
        "german": "德文",
        "got_it": "知道了",
        "hebrew": "希伯來文",
        "hi_res_lossless": "Hi-Res 無損",
        "hide_song_status": "隱藏歌曲來源狀態",
        "hide_song_status_subtitle": "在播放器中隱藏「播放自…」或「點播者…」提示文字",
        "hide_volume_bar": "隱藏音量條",
        "hide_volume_bar_subtitle": "從主播放器畫面中移除音量滑桿",
        "high": "高",
        "high_quality": "高音質",
        "hindi": "印地文",
        "history": "歷史紀錄",
        "home": "首頁",
        "hours_minutes_short": "%1$lld 小時 %2$lld 分鐘",
        "image_cache_cleared": "已清除圖片快取",
        "import_backup_title": "要匯入備份嗎？",
        "import_backup_warning": "這將會以檔案內容取代此裝置目前的設定與收聽紀錄，建議先匯出目前資料以防遺失。",
        "import_data": "匯入資料",
        "import_data_subtitle": "以備份檔案取代此裝置上的設定與收聽紀錄",
        "in_use": "使用中",
        "indonesian": "印尼文",
        "instrumental": "純音樂",
        "integrate_spotify_canvas": "設定 Spotify Canvas",
        "italian": "義大利文",
        "japanese": "日文",
        "keep_diagnostic_log": "保留診斷日誌",
        "keep_diagnostic_log_subtitle": "將 BitChord 的運作紀錄寫入本機檔案以協助排錯；關閉時會刪除該檔案。",
        "language": "語言",
        "legacy_mesh_gradient": "經典網格漸層",
        "legacy_mesh_gradient_subtitle": "恢復舊版播放器的漂浮漸層背景效果",
        "library": "音樂庫",
        "library_sign_in_description": "登入 Google 帳號即可檢視你喜歡的歌曲、播放清單和 YouTube Music 收聽紀錄。",
        "light": "淺色",
        "like": "喜歡",
        "listen_together": "一起聽",
        "listen_together_code": "派對代碼",
        "listen_together_custom_server": "使用自訂伺服器",
        "listen_together_host": "主持人",
        "listen_together_host_only_notice": "只有主持人可以控制播放",
        "listen_together_in_party": "派對中 · %1$@",
        "listen_together_jam": "%1$@ 的一起聽",
        "listen_together_jam_unnamed": "一起聽",
        "listen_together_open": "一起聽",
        "listen_together_open_count": "一起聽 · %1$lld 人",
        "listen_together_party_size": "派對人數",
        "listen_together_ping": "%1$lld ms",
        "listen_together_subtitle": "分享代碼並與好友即時同步聆聽音樂",
        "listening_history": "收聽紀錄",
        "local_music": "本機音樂",
        "local_music_folder": "本機音樂資料夾",
        "lossless": "無損",
        "loudness_normalization": "響度標準化",
        "loudness_normalization_subtitle": "讓所有曲目維持一致的音量大小",
        "low": "低",
        "lyrics_already_in_language": "歌詞已經是%1$@",
        "lyrics_already_romanized": "這些歌詞已經是拉丁字母",
        "lyrics_by": "歌詞來源：%1$@",
        "lyrics_offset": "歌詞時間偏移",
        "lyrics_saved_with_download": "歌詞已隨此次下載儲存",
        "lyrics_share_description": "將挑選的歌詞與專輯封面排版成分享卡片。",
        "lyrics_share_pick_limit": "卡片已滿",
        "lyrics_share_story": "做成限時動態",
        "lyrics_share_story_revert": "回到卡片",
        "lyrics_share_title": "分享歌詞",
        "lyrics_sources": "歌詞來源",
        "medium": "中",
        "minutes_listened": "收聽分鐘數",
        "minutes_short": "%1$lld 分鐘",
        "miscellaneous": "其他",
        "mobile_data": "行動網路",
        "more": "更多",
        "name": "名稱",
        "new_playlist": "新增播放清單",
        "no_lyrics_found": "找不到歌詞",
        "no_lyrics_sources_enabled": "無（將不會載入歌詞）",
        "no_playlists_yet": "還沒有播放清單，點擊上方選項建立一個吧。",
        "no_results": "沒有搜尋結果",
        "no_tracks_here": "這裡沒有曲目",
        "not_signed_in": "未登入",
        "nothing_downloading": "目前沒有下載任務",
        "nothing_matches": "找不到與「%1$@」相符的內容",
        "nothing_to_explore": "目前沒有可探索的內容",
        "now_playing": "正在播放",
        "off": "關閉",
        "on_device": "裝置上",
        "on_mobile_data": "使用行動網路時",
        "on_wifi": "使用 Wi-Fi 時",
        "open_album": "開啟專輯",
        "open_artist": "開啟藝人",
        "open_lyrics": "歌詞",
        "password": "密碼",
        "pause": "暫停",
        "personal_phone": "%1$@ 的 iPhone",
        "pin": "釘選",
        "pinned": "已釘選",
        "play": "播放",
        "play_next": "下一首播放",
        "play_next_on_swipe": "滑動歌曲時下一首播放",
        "playback": "播放",
        "played_by": "由 %1$@ 點播",
        "playing_from": "播放自 %1$@",
        "playing_radio": "正在播放 %1$@ 電台",
        "playlist": "播放清單",
        "playlist_name": "播放清單名稱",
        "playlists": "播放清單",
        "polish": "波蘭文",
        "portuguese": "葡萄牙文",
        "prefer_music_only": "優先播放純音樂版本",
        "prefer_music_only_subtitle": "播放 MV 時顯示影片資訊，同時自動尋找並載入純音訊專輯版本",
        "previously_played": "先前播放",
        "quality_hourly": "%1$@ · %2$@",
        "quality_per_track": "%1$@ · 每首約 %2$@",
        "queue": "播放佇列",
        "recent_search_remove": "從最近搜尋移除「%1$@」",
        "recent_searches": "最近搜尋",
        "reduce_animation": "減少動態效果",
        "reduce_animation_subtitle": "固定播放器背景漸層，停止動態流動效果",
        "reduce_dynamic_blur": "減少動態模糊",
        "reduce_dynamic_blur_subtitle": "以實色背景取代整個 App 的毛玻璃模糊效果",
        "remove_from_library": "從音樂庫移除",
        "remove_from_liked": "從喜愛的歌曲中移除",
        "remove_from_queue": "從播放佇列中移除",
        "rename": "重新命名",
        "rename_playlist": "重新命名播放清單",
        "repeat_all": "循環全部",
        "repeat_off": "關閉循環",
        "repeat_one": "單曲循環",
        "replay": "Replay",
        "replay_genres_disabled_subtitle": "關閉時會隱藏 Replay 的曲風統計圖表",
        "replay_genres_enabled_subtitle": "向 Last.fm 查詢藝人曲風（僅傳送藝人名稱）",
        "replay_subtitle": "你的熱門歌曲、藝人、專輯與曲風",
        "retry": "重試",
        "revert_to_original": "還原為原始版本",
        "rich_presence": "Rich Presence",
        "russian": "俄文",
        "save": "儲存",
        "saved_bang": "已儲存！",
        "saved_to_downloads": "已儲存到下載項目",
        "saved_to_youtube_music": "已儲存到 YouTube Music",
        "scrobble_primary_artist_only": "僅記錄主要藝人",
        "scrobble_primary_artist_only_subtitle": "當曲目包含多位藝人時，僅記錄第一位藝人",
        "scrobbling": "Scrobbling",
        "search": "搜尋",
        "search_empty": "在 YouTube Music 搜尋數百萬首歌曲。",
        "search_hint": "搜尋歌曲、藝人、歌詞等",
        "search_this_folder": "搜尋此資料夾",
        "search_this_list": "搜尋此清單",
        "second_button": "第二個按鈕",
        "seconds_short": "%1$lld 秒",
        "select_all": "全選",
        "selected": "已選擇",
        "settings": "設定",
        "settings_search_empty": "找不到符合「%1$@」的設定",
        "settings_search_hint": "搜尋設定",
        "share": "分享",
        "share_diagnostic_log": "分享診斷日誌",
        "share_diagnostic_log_subtitle": "身邊沒有 Mac 時可透過此處傳送日誌檔案",
        "share_my_replay": "分享我的 Replay",
        "share_your_lyrics": "分享你的歌詞卡片",
        "shelf_similar_to": "與 %1$@ 類似",
        "shelf_song_item": "歌曲",
        "show_all": "顯示全部",
        "show_nerd_stats": "顯示音訊技術資訊",
        "show_nerd_stats_subtitle": "在播放器顯示編解碼器、位元率與取樣率",
        "show_queue_history": "顯示佇列歷史紀錄",
        "show_queue_history_subtitle": "在播放佇列的「正在播放」上方顯示最多 25 首先前播放的歌曲",
        "shuffle": "隨機播放",
        "shuffle_off": "隨機播放已關閉",
        "shuffle_on": "隨機播放已開啟",
        "sign_in": "登入",
        "sign_in_youtube_music": "登入 YouTube Music",
        "sign_out": "登出",
        "signed_in": "已登入",
        "skip_silence": "跳過靜音片段",
        "skip_silence_subtitle": "自動略過超過一秒的空白靜音",
        "sleep_timer": "睡眠計時器",
        "smart_version_alignment": "智慧音訊對齊",
        "smart_version_alignment_subtitle": "分析音訊波形以精準對齊對應的播放時間點",
        "smb": "SMB",
        "smb_not_configured": "請在「來源」中連線共享資料夾",
        "smb_subtitle": "共享資料夾中的音樂",
        "something_went_wrong": "發生錯誤",
        "song_added_to_playlist": "已加入播放清單",
        "song_already_in_playlist": "已在播放清單中",
        "song_cache_cleared": "已清除歌曲快取",
        "song_cache_limit": "歌曲快取上限",
        "songs": "歌曲",
        "sort_date_added": "新增日期（最新優先）",
        "sort_default": "預設排序",
        "sort_library": "排序",
        "sort_title_ascending": "依名稱排序（A 到 Z）",
        "sort_title_descending": "依名稱排序（Z 到 A）",
        "source": "來源",
        "sources_subtitle": "音訊來源與優先順序",
        "spanish": "西班牙文",
        "spatial_audio": "空間音訊",
        "spatial_audio_atmos_subtitle": "此曲目已暫停：Dolby Atmos 本身已具空間音訊",
        "spatial_audio_subtitle": "拓展立體聲場，帶來更身歷其境的聽感",
        "standard": "標準",
        "start_radio": "開始電台",
        "status": "狀態",
        "storage": "儲存空間",
        "subscriptions": "訂閱內容",
        "suggested": "推薦歌曲",
        "swipe_adds_to_queue": "關閉時，滑動歌曲會加入至播放佇列尾端",
        "swipe_plays_next": "滑動歌曲時將其設為下一首播放",
        "switch_account": "切換帳號",
        "switch_to_grid_view": "切換為網格檢視",
        "switch_to_list_view": "切換為列表檢視",
        "synced_lyrics": "同步歌詞",
        "synced_lyrics_subtitle": "播放時依演唱進度逐行亮起歌詞",
        "system": "跟隨系統",
        "test": "測試",
        "testing": "測試中…",
        "thai": "泰文",
        "theme": "外觀主題",
        "this_phone": "這支 iPhone",
        "top_album": "熱門專輯",
        "top_albums": "熱門專輯",
        "top_artist": "熱門藝人",
        "top_artists": "熱門藝人",
        "top_song": "熱門歌曲",
        "top_songs": "熱門歌曲",
        "translation_language": "歌詞翻譯語言",
        "translation_language_subtitle": "跟隨 App 語言",
        "turkish": "土耳其文",
        "undo_dislike": "取消不喜歡",
        "unknown_artist": "未知藝人",
        "unpin": "取消釘選",
        "up_next": "接下來播放",
        "upgrade_quality": "提升音質",
        "upload_to_webdav": "上傳到 WebDAV",
        "username": "使用者名稱",
        "vietnamese": "越南文",
        "webdav": "WebDAV",
        "webdav_empty": "WebDAV 伺服器上找不到音訊檔案，請在設定中檢查 URL。",
        "webdav_not_configured": "請在「來源」中連線伺服器",
        "webdav_subtitle": "你伺服器上的音樂",
        "widget_next": "下一首",
        "widget_previous": "上一首",
        "wifi": "Wi-Fi",
        "wifi_only_download_refusal": "目前設定為僅限 Wi-Fi 下載，請在設定中關閉此選項以改用行動網路。",
        "work_out_genres": "分析曲風",
        "your_data": "你的資料",
        "your_lyrics_card": "你的歌詞卡片",
        "your_replay": "你的 Replay",
    ]
}
