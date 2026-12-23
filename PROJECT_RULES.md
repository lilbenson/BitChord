# BitChord 客製版永久開發規則（PROJECT_RULES）

> 新對話（含手機雲端接續開發）開始進行任何修改前，請先完整閱讀本檔案並嚴格遵守。

## 1. 分支與程式碼覆蓋架構
- **唯一目標分支**：固定操作 `lilbenson/BitChord` 的 `custom-ui-1.3.4`（遠端 `origin/custom-ui-1.3.4`），**絕不誤改 `main`**。
- **推送防同名 Tag 衝突**：因遠端存在同名 tag `custom-ui-1.3.4`，拉取與推送請明確指定分支 ref：
  ```bash
  git fetch origin refs/heads/custom-ui-1.3.4:refs/remotes/origin/custom-ui-1.3.4
  git push origin HEAD:refs/heads/custom-ui-1.3.4
  ```
- **客製程式碼位置**：所有客製 UI 與功能修改一律寫在 `custom-overlay/` 底下對應完整路徑（例如 `custom-overlay/App/BitChord/...`、`custom-overlay/BitChordKit/...`）。
  - 建置腳本 `scripts/build-custom-ipa.sh` 會先 checkout 上游 `1.0.2` 基底（`390b05884987c018b2efffaef535a92d9f3d9999`），再執行 `cp -R custom-overlay/. "$WORK/base/"` 覆蓋後編譯 IPA。
  - `.circleci/config.yml` 與 `custom-overlay/.circleci/config.yml` 必須保持同步（皆為 `manual_build.default: true`）。
- **正則安全守則**：嚴禁使用 `try! NSRegularExpression` 或 `preconditionFailure` 初始化正則，亦不可在 Swift raw string 內寫 `\u{...}`；一律使用安全建構與合法 ICU 語法。

## 2. 嚴格禁區（絕對禁止更動）
1. **核心音訊與播放引擎**：絕不改動等化器（EQ）、空間音訊 DSP 演算法、核心音訊引擎內部緩衝管線、`AudioPlayerEngine`、`PlaybackDeck`、`AudioPipeline`，以及**播放頁空間音訊按鈕**。
2. **【預設凍結禁區】無損音質升級、來源啟動預熱、熔斷重試、交接與雙層持久化快取**：
   - 目前版本的無損升級速度與穩定度已達最佳狀態（實測約 10–12 秒即完成 `AudioToolbox · FLAC 24-bit / 44.1 kHz` 位元精準交接）。
   - **除非使用者在該輪對話中明確點名授權修改**，否則後續任何 UI、歌詞、動畫或一般功能修改**嚴格禁止觸碰、重構或順手調整**以下模組與檔案：
     - 雙層持久化快取與快取層：`PersistentLosslessMatchStore.swift`、`LosslessAudioFileCache.swift`、`LosslessResolutionCache.swift`、`PlaybackSourceFactory.swift`
     - 無損升級排程、來源預熱、第一順位深挖重試、次要來源熔斷與熱切換交接：`QualityUpgradeController.swift`、`SourceResolver.swift`、`SourceWarmupManager.swift`、`SourceEnvironment.swift`、`AddonClient.swift`、`AddonSource.swift`、`SharedCalls.swift`、`AudioPlayerEngine+Swap.swift`、`ManualLosslessMappingStore.swift`
     - **已驗收無損升級 120Hz 流暢度優化模組（方案 A＋B）**：`SegmentedAudioSource.swift` 並發數收斂（`concurrency = 14`＋`.utility` 優先級）、`PlayerParts.swift` 中 `PlayerQualityScrubberHost`／`PlayerOutputCaptionHost` 狀態隔離、`LosslessUpgradeDiagnostics.swift` 中 `AudioRouteLosslessGate` 事件驅動路由快取、`NowPlayingScreen.swift` 中 `PlayerStreamChangeObserver` 隔離觀察，以及 `LosslessAudioFileCache.swift` 背景磁碟檢查（嚴禁回退為主執行緒同步 I/O 或破壞升級流暢度）。
3. **【已驗收 Perfect 永久凍結禁區】純音樂配對守門員與全介面真實比例 UI**：
   - 以下模組已於真機驗收通過（Perfect），**未經使用者明確點名授權一律禁止改動**：
     - **跨語系 `browseId` 配對守門員與快取**：`Song.swift`（版本標記／非錄音室攔截）、`TrackMatcher.swift`（全員歌手與 `browseId` 嚴格比對）、`YTMusicRepository.swift`（`hl=en`/`gl=US` 跨語系備援）、`AudioVersionMatchCache.swift`（版本／TTL／LRU 自動清理快取）。
     - **歌單列表（`SongRow`）與底部 `MiniPlayer` 真實比例排版**：支援 1:1 專輯、16:9 橫式 MV、直式官方專輯完整呈現不裁切、固定槽位歌名對齊、無灰框鬼影（`SongRow.swift`、`ArtworkImage.swift`、`MiniPlayer.swift`）。
     - **主播放頁 1:1 滿版大封面原始尺寸、直式封面無灰框鬼影呈現、以及封面 ↔ 歌詞頁轉場動畫**（`NowPlayingScreen.swift`、`PlayerArtwork.swift`、`NowPlayingMotion`）。
4. **識別資訊**：絕不改動 Bundle ID（`com.music.bitchord`）。
5. **已穩定修正的佈局與功能**：絕不隨意重構或破壞 `RootTabView`／`MiniPlayer` 的硬體底欄 `safeAreaInset` 與鍵盤避讓邏輯、歌單直向搜尋框防遮擋 `scrollTo("search")`、搜尋收合動畫、設定頁空間音訊位置、Cover Flow、首頁節慶歌單與排行榜。
6. **最小幅度修改與機密保護**：僅修改本次任務相關檔案；嚴禁提交或推送 `.env`、`.cm_last_build` 或任何 API Token。

## 3. SideStore 發布與 CI 規則
- **繁體中文更新說明＋版號遞增**：
  - 每次功能或 UI 修改，必須在根目錄 `CHANGELOG.md` 的 `## [Unreleased]` 撰寫清楚的繁體中文條列說明。
  - 每次打包必須遞增 `MARKETING_VERSION` 與 `CURRENT_PROJECT_VERSION`（`scripts/build-custom-ipa.sh` 自動從 `custom-source.json` 遞增並產出唯一檔名 `BitChord-<VERSION>-<BUILD>.ipa`），並由 `scripts/update_custom_source.py` 將繁中改動說明寫入 `custom-source.json` 的 `versionDescription` 與 `versions[0].localizedDescription`（若未寫 `CHANGELOG.md` 則自動擷取自上一版以來的 git commit 條列）。
- **CI 防無限迴圈（`[skip ci]` 規則）**：
  - 推送至 `custom-ui-1.3.4` 預設自動觸發 CircleCI 打包與 GitHub Release 上傳（保留最新 3 份 `.ipa`）。
  - **CI 自動回寫 `custom-source.json` 與 `CHANGELOG.md` 的 commit 必須帶 `[skip ci]`**，防止無限迴圈。
  - 僅備份進度或更新文件、不想觸發打包時，亦請在 commit 訊息加上 `[skip ci]`。
- **SideStore 訂閱網址**：
  - 務必使用明確分支路徑：`https://raw.githubusercontent.com/lilbenson/BitChord/refs/heads/custom-ui-1.3.4/custom-source.json`（GitHub Raw CDN 約有 3–5 分鐘快取）。

## 4. 效能規則
- **禁止捲動期間每幀重繪 SwiftUI**：歌單滾輪／捲動條與橫向卡片列表嚴禁在捲動或拖曳時每幀寫入 SwiftUI `@State` 導致整頁重繪。
- **建議實作方式**：
  - 快速滾輪採純 UIKit 層（透過 `NSKeyValueObservation` 監聽 `UIScrollView`、直接更新 `CALayer` 與 `UIScrollView.contentOffset.y`），保持直橫向 60/120Hz 零卡頓。
  - 橫向卡片／視覺過渡優先採用 iOS 原生 `scrollTransition`、單一門檻隔離觀測或 GPU 快取（`.drawingGroup()`）。

## 5. 目前進度追蹤

### 已完成並已打包發布於 `custom-ui-1.3.4`
- **v1.3.64+ (即將打包)**
  - **更新 `PROJECT_RULES.md` 永久凍結禁區**：正式將已驗收通過（Perfect）的歌單列表（`SongRow`）／`MiniPlayer` 真實比例排版與文字對齊、主播放頁 1:1 滿版大封面／直式封面無灰框／封面↔歌詞轉場動畫，以及跨語系 `browseId` 配對守門員與 `AudioVersionMatchCache` 列入永久凍結禁區。
  - **修復主播放頁左右滑動切歌偏左跳回與新舊歌名／封面疊影**：移除 `PortraitPlayer.mainBlock` 外層 `VStack` 會造成座標左偏漂移的 `.animation(..., value: artSize)`；將水平滑動位移（`placed.offset`）改套於 `PlayerDock` 固定滿寬置中舞台外層；切歌瞬間以無動畫重設 `swipeTranslation` 並於 `PortraitArtworkOverlay` 切換新曲目時停用 `rect` 座標補間（保留同曲封面↔歌詞與同曲 16:9→1:1 升級動畫）；移除 `PlayerCredits` 造成新舊文字重疊的 `.animation(..., value: title/artist)` 並補 `.contentTransition(.identity)`，同時移除 `PlayerSleeve` 切圖交叉疊影動畫。
- **v1.3.63 (Build 83, `56f961f` → `0fdcc61`)**
  - **純 UI 修復 3 項封面真實比例與 Cover Flow 滑動 Bug**：`HomeShelves.swift` Cover Flow 統一水平吸附槽位寬度（上限 `268pt`）＋`.viewAligned(limitBehavior: .never)` 徹底解決 16:9 MV 卡片吸附卡住；`PlayerArtwork.swift`／`NowPlayingScreen.swift` 讓 `fittedSize` 貼合直式專輯真實比例並於載圖後移除 `PlayerSleeve` 底層 `Color.black.opacity(0.18)` 消除 1:1 灰框鬼影（標準 1:1 專輯滿版尺寸與轉場動畫不變）；`ArtworkImage.swift`／`MiniPlayer.swift`／`SongRow.swift` 依真實圖片比例呈現直式專輯、1:1 與 16:9（外框槽位對齊且零灰邊）。
- **v1.3.62 (Build 82, `b50ef2a` → `eb2beb2`)**
  - **首頁「立即收聽 → 最近播放」Cover Flow 真實比例自適應＋純音樂一致規則**：於 `HomeShelves.swift` 新增 `RecentCoverFlowCard`／`AdaptiveCoverFlowArtworkCard`，固定輪播區間高度並依圖片真實比例動態計算 1:1 專輯、16:9 MV 與直式（9:16／3:4）卡片寬度（含寬高保護與自適應底部漸層白字資訊層），完整保留 3D 滑動與置中吸附手感並與 `AudioVersionMatchCache` 同步就地翻牌。
  - **跨語系歌手 `browseId` 優先比對＋`en`/`US` 備援檢索**：`Song`／`InnerTubeParser` 收集全部歌手 `artistIds`，`TrackMatcher.strictOfficialArtistScore` 優先比對 `browseId`（解決 `Mariah Carey` ↔ `瑪麗亞凱莉` 等跨語系匹配，同時保留合唱全員與 `DJ`/`Cover` 攔截），`YTMusicRepository.resolveAudio` 補上 `hl=en`/`gl=US` `canonicalMetadata` 二次查詢與候選正規化校驗，並升版 `AudioVersionMatchCache.schemaVersion = 2` 自動失效重驗。
- **v1.3.61 (Build 81, `1c468be` → `d61e8ed`)**
  - **全介面封面比例一致化與高畫質單一來源**：以 `Song.isWidescreenMVCover`＋`SongRowArtwork` 統一歌單、排行榜、佇列、`MiniPlayer`（自適應 1:1／圓角 16:9 且固定高度不擠壓歌名）、歌詞頂部縮圖與主播放頁（保留 1:1 滿版大封面不動、MV 鎖定 16:9）的封面形狀；開關關閉時零轉換、完整還原原比例。
  - **嚴謹純音樂配對守門員（含合唱全員與 LIVE／伴奏版本鎖定）**：`TrackMatcher.bestOfficialAudioForVideo`＋`Song.recordingVersionTags` 剝離影劇宣傳後綴（如 `Netflix影集《影后》片尾曲`）、保留版本詞並要求 `LIVE`／伴奏僅配官方同版本專輯、全員歌手精準驗證（如 `蔡依林 X 韋禮安` 不得配單人版、`Wham!` 不得配 `DJ Wham Bam`）與片長雙向防呆（`< 45s`、`< 65%`、`> 125%` 且 `> +30s`）。
  - **清單可見優先漸進翻牌＋播放中不斷音熱切與 16:9→1:1 美感變形＋自動清理快取 `AudioVersionMatchCache`**：`AudioVersionMatchCache`（`Library/Caches/BitChord/AudioVersionMatchCache/matches.json`）採獨立每列觀測槽（零整頁重繪）、可見優先最多 3 併發、App 版本＋schema 連動失效、成功 14 天／查無 3 天 TTL、1,500 筆 LRU 並串接設定頁清除；播放中不暫停即播，背景驗證＋預熱 1:1 封面後於當下秒數熱切並以 `.spring(response: 0.42, dampingFraction: 0.86)` 平滑變形交叉淡入淡出。
- **v1.3.60 (Build 80, `3c407c1` → `5553899`)**
  - **強化「優先播放純音樂版本」三分流守門員**：`Song.isNonStudioRecording` 攔截 `LIVE`／現場／純享／Cover／Acoustic／Remix／DJ／伴奏／Karaoke／綜藝電視台頻道；`TrackMatcher.bestOfficialAudioForVideo` 與 `YTMusicRepository.resolveAudio` 強制主歌手正規化精準一致（修正 `Wham! -> DJ Wham Bam`）與片長防呆（嚴格淘汰 `< 45s`、`< 65%` 原長或異常過長，修正 `Laufey 2:30 -> 0:16`），未過關直接安全保留原曲與原封面。
  - **MV 封面所見即所得高畫質升級＋固定 16:9 鎖定容器＋列表／MiniPlayer 統一 1:1 縮圖**：`Artwork.uncropped` 保留 `lh3.googleusercontent.com` 原正方形比例升級至 `=w1200-h1200`、對 `i.ytimg.com` 同 `videoId` 依序抓 `maxresdefault -> sddefault -> hqdefault -> 0.jpg`（含過濾 120×90 假佔位圖）；MV 曲目停用 Canvas 覆蓋並於首幀鎖定與控制列左右切齊之 16:9 圓角容器（不影響 1:1 官方專輯滿版大封面）；`SongRow`、`MiniPlayer` 與全部歌曲列統一固定 1:1 圓角正方形去黑邊填滿。
- **v1.3.59 (Build 79, `0954f6e` → `cd2f450`)**
  - **還原播放頁直向大封面原始尺寸與邊距**：移除 `NowPlayingScreen.swift` 中重複扣除 `insets.top + insets.bottom + spread` 的 `settledMainHeight` 計算，完整恢復播放中滿版對齊與暫停微縮比例，同時保留 `v1.3.58` 的雙標題互斥淡入淡出、跑馬燈轉場暫停、單行歌詞不疊影與 `.compositingGroup()` 動畫優化。
  - **4 項安全效能與快取清理微調**：`SettingsScreen.swift` 的「清除歌曲快取」補上 `LosslessAudioFileCache.shared.clearAll()`；`CustomPlaylistCoverStore`、`ChartsService`、`SeasonalPlaylistService` 磁碟 I/O 與圖片解碼全面移出主執行緒；`LyricFrameClock`、`PlayerDock`、`PlaylistReorderSheet`、`AppModel` 補齊 `CADisplayLink`／`NotificationCenter` `deinit` 清理；`SeasonalEditorialPosterView` 外層套用 `.drawingGroup()` 光柵化快取。
- **v1.3.58 (Build 78, `2d90989` → `a24dc39`)**
  - **永久凍結無損升級與雙層快取規則**：於 `PROJECT_RULES.md` 新增無損音質升級、來源預熱、熔斷重試、交接與雙層持久化快取之預設凍結禁區。
  - **純 UI 層修復播放頁「封面 ↔ 歌詞」切換疊影與動畫不同步**：將直向 `PortraitPlayer` 內 `Group` 改為 `ZStack(alignment: .top)` 杜絕轉場期間垂直高度平分造成封面偏左縮放後跳回置中；移除 `credits` 互相碰撞的 `matchedGeometryEffect + .transition(.identity)` 改為互斥快速淡出（`0.08s`）＋延遲淡入（`0.20s`，延遲 `0.11s`）並補 `.clipped()`；轉場期間立即無動畫固定 `PlayerMarqueeText` 偏移於起點不裁切跳位；統一轉場彈簧為 `.spring(response: 0.34, dampingFraction: 0.88)` 讓封面、按鈕、底欄與歌詞同步進退；單行歌詞預覽與地球／`A文` 按鈕改為嚴格互斥淡出不穿插；歌詞列表改以 `.compositingGroup()` 整體淡出並保持 `blurEnabled` 穩定，消除雙語歌詞轉場逐行重算模糊掉幀。
- **v1.3.57 (Build 77, `4006fae` → `aa72d21`)**
  - **徹底修復自動無損升級 30 秒卡頓、靜默放棄交接與勾選狀態不同步**：
    - `AudioPlayerEngine+Swap.swift` 調整 `swapLead = 2.5s`／`swapMinBuffer = 1.0s` 並恢復 8 秒無縫交接逾時後之 120ms 淡出＋`load(item, startingAt: position)` 可靠切軌退回機制；
    - `QualityUpgradeController.swift` 收斂 `swapTimeout = 10s`／`watchTimeout = 6s`／`proveTimeout = 9s`／`proveStall = 6s`／`proveCeiling = 25s`，修復 `watch` 盲轉 28 秒並延後 `LosslessAudioFileCache` 至確認無損穩定播放 2.5 秒後才下載；
    - `ManualLosslessMappingStore`＋`SourceResolver`＋`LosslessVersionPickerSheet` 拆分 `pending` 與 `active`，僅於音訊管線實際切為無損後才打勾，失敗立即清除且允許手動重套同版本。
- **v1.3.56 (Build 76, `ceafed4` → `a1231d1`)**
  - **雙層持久化無損快取（配對表＋本機音檔 2 GB LRU）**：新增 `PersistentLosslessMatchStore`（`Application Support/LosslessMatchCache/matches.json`，只存成功配對，跨重啟與 SideStore 更新，過期後一步直取 `/stream/<externalTrackID>` 跳過搜尋）與 `LosslessAudioFileCache`（`Application Support/LosslessAudioCache/`，2 GB LRU＋檔案完整性校驗，回傳本地 `file://` 0 ms 秒播無損），並一次性將預設 `audioCacheLimitBytes` 由 512 MB 放寬至 2 GB。
  - **根治新歌自動升級卡 30 秒但手動秒過瓶頸**：為無損升級建立獨立高優先級 `SourceEnvironment.losslessSession` 與封面／歌詞隔離；修復 `SharedCalls` 僵屍連線死鎖（10 秒自動淘汰＋`clearAllTrackCalls`）；將搜尋／取網址／首字節／Proof 逾時分別收斂為 5.5s／6s／5–6s／12s，遇逾時或斷線立刻中止僵屍 Socket 並以 `Connection: close` 自動重連 1 次。
  - **佇列下一首輕量背景預解析**：目前曲目穩定播放 ≥ 4 秒且無損就緒後，於 `.utility` 背景預先解析下一首寫入第一層配對與網址快取（零音訊下載、不搶頻寬）。
- **v1.3.55 (Build 75, `aaf5156` → `ba18959`)**
  - **移除設定頁「其他」兩項過時開關**：移除「滑動歌曲時下一首播放（`swipeToPlayNext` / `playNextOnSwipe`）」與「隱藏歌曲來源狀態（`hideSongStatus`）」，同步將 `LocalMusicRows` 改用雙向 `SwipeToQueue` 並清理 `AppSettings`、`AppSettingsKeys`、`AppSettingsTests`、`SettingsSearch`、`L10n`、`LanguageBundle` 與 `Localizable.xcstrings` 殘留鍵值（保留 `queueFromSwipe` 相容入口預設下一首播放以相容基底 `LocalMusicView.swift`）。
- **v1.3.54 (Build 74, `bb3628d` → `dfa8d9e`)**
  - **首頁「節慶與季節應景歌單」編輯精選質感海報封面**：於 `SeasonalPlaylistService.swift` 新增可重用 `SeasonalEditorialPosterView`（12 節慶／季節 × 4 組暗調多層漸層色盤＋光暈＋幾何紋理＋13% 模糊氛圍底圖＋SF Symbol＋繁中／英文標題），套用於首頁節慶卡片與 `AlbumPlaylistScreen`／`DetailComponents` 節慶歌單頂部封面，不影響一般專輯、立即收聽與自訂歌單。
  - **「優先播放純音樂版本」智慧封面比例＋MV 官方起始封面退回與隨機影格過濾**：於 `Song.swift`（`Artwork`）與 `InnerTubeParser.swift` 嚴格過濾 `/1.jpg`–`/3.jpg`、`/hq1`–`/sd3` 等影片中段隨機截圖，強制採用 `maxresdefault.jpg` → `sddefault.jpg` → `hqdefault.jpg` → `0.jpg` 官方起始封面退回鏈；`ArtworkImage`、`PlayerArtwork`、`NowPlayingScreen`、`LandscapePlayer` 與 `DetailComponents` 依官方封面真實比例完整呈現（長方形專輯封面保留原始比例不硬切），4:3 帶黑邊縮圖僅輕度裁除上下黑邊至 16:9 保留完整主畫面。
- **v1.3.53 (Build 73, `b63352a` → `c63452a`)**
  - **無損來源第一順位深挖重試＋次要來源 2.8s 短超時與 15 分鐘熔斷**：`SourceResolver` 優先深挖第 1 順位來源（原標題→乾淨去後綴標題→冷啟動暫時性錯誤 `0.7s` 延遲重試一次），確認查無此曲後才以 `2.8s` 短超時並行詢問第 2+ 次要來源；`SourceWarmupManager` 新增次要來源連續 2 次失敗／超時／空結果觸發 15 分鐘熔斷冷卻（`SESSION EXPIRED` 立即略過）。
  - **強化「優先播放純音樂版本（`preferMusicOnly`）」全局生效**：`InnerTubeParser` 與 `ChartsStore` 開啟後優先抓純歌曲榜（Top Songs）避開 `TOP 100 VIDEOS` 並背景批次將殘留 MV 換為官方 ATV；`Song.needsOfficialAudioLookup`＋`YTMusicRepository.resolveAudio(..., force: true)`＋`PlayerController.swapCurrent` 強制將歌單／節慶／排行榜／搜尋 MV 替換為官方純音軌並立即接力觸發無損升級。
- **v1.3.52 (Build 72, `dc433f5` → `db384e7`)**
  - **修復無損升級變慢／無果退化**：`QualityUpgradeController` 升級與預熱任務改為 `.userInitiated`、冷卻由 `2.5s` 收斂為 `0.8s`、修復短暫緩衝誤判 `.unavailable`、`swapTimeout` 恢復至 `18s`、`AddonClient.callTimeout` 收斂為 `10s`。
  - **非阻塞來源啟動預熱＋樂觀快取＋Single-Flight 秒播無縫接力（`SourceWarmupManager`）**：冷啟動／長背景喚醒／偵測版本更新後（清舊 session 與負向快取、保留歌單／設定／歌詞）僅針對「已啟用」來源背景並行預熱；持久化樂觀快取零等待開播，冷窗期秒播後於第一個來源喚醒瞬間自動接力升級；「設定 → 來源」頁即時顯示快取狀態並改為並行檢查所有來源。
  - **無損並行競速＋歌名正規化二次重試＋健康降權**：`SourceResolver` 改為 `TaskGroup` 並行競速（尊重排序 `1.2s` 寬限，勝出即取消慢速請求）、`TrackMatcher.cleanedRetryTarget` 自動去後綴重試、超時／429 暫降權 120s、`SESSION EXPIRED`／401/403 本次啟動自動略過並詳記耗時 log。
- **v1.3.51 (Build 71, `f402a9d` → `512ccde`)**
  - **緊急修復歌單／專輯無法上下捲動 Bug**：以純 UIKit `UIPanGestureRecognizer`＋`UIGestureRecognizerDelegate`（每 `UIScrollView` 單一共享 `RowSwipeCoordinator`，`gestureRecognizerShouldBegin` 嚴格檢查 `abs(vx) > abs(vy) * 1.25` 與右側 28pt 滾輪／左側 24pt 返回避讓）完全取代原本劫持垂直滑動的 SwiftUI `DragGesture`，並於右側滾輪補上 `hitTest` 回傳 `nil` 雙重保護。
  - **統一歌曲列側滑圖示為「•••」選單同款 SF Symbols**：右拉「下一首播放」統一使用 `text.insert`（`AppSymbol.playNext`）、左拉「加入播放佇列」統一使用 `text.append`（`AppSymbol.addToQueue`），20pt semibold 視覺置中，保留 BitChord 緋紅／深靛紫雙段變色回彈與 Medium 震動。
- **v1.3.50 (Build 70, `38aab1c` → `392394d`)**
  - **歌詞頁底部過大空白收斂**：將 `LyricsList` 尾端留白由 `max(viewportHeight * 0.68, 140) + 116pt`（約 400–540pt）收斂為 `152pt`（控制列顯示）／`76pt`（控制列隱藏），雙語與單語末行皆完整避開漸層與地球／`A文` 按鈕。
  - **播放頁點擊小封面放大／切回歌詞動畫流暢度優化**：`PlayerArtworkLoader.sharedImage(for:)` 共用記憶體解碼封面（零主執行緒讀盤）、`PortraitBackdropView` 套用 `.drawingGroup()` 隔離 GPU 渲染、`PortraitArtworkOverlay` 隔離高頻狀態、過渡期間（360ms）暫緩歌詞多列即時 `.blur()` 與跑馬燈重繪並消除標題短暫消失閃爍，統一彈簧 `.spring(response: 0.38, dampingFraction: 0.88)`。
  - **歌曲列 Spotify 風格兩段式回彈左右滑動（BitChord 主題配色）**：右拉「下一首播放」（BitChord 緋紅 `AppTheme.accentRed`＋`text.line.first.and.arrowtriangle.forward`）、左拉「加入佇列」（深靛藍紫羅蘭＋`text.badge.plus`），68pt 門檻搭配圖示彈跳＋Medium Haptic，水平方向鎖定＋右側 28pt 防滾輪衝突，狀態完全隔離於單一歌曲列。
- **v1.3.49 (Build 69, `5d4b7c9` → `ce2d5c9`)**
  - **專輯頁底部新增「更多來自 [歌手名]」橫向其他專輯區塊**：於 `CollectionsStore` 快取並背景抓取主歌手其他專輯／EP（排除目前專輯、無資料自動隱藏），於 `AlbumPlaylistScreen` 以方形圓角封面＋兩行標題＋年份橫向整排呈現並收斂多餘底部留白。
  - **播放頁收放動效滑順化＋點擊單行歌詞放大過渡置中**：統一 `NowPlayingMotion` 與 `PlayerDockMotion` 彈簧曲線（`response: 0.42, dampingFraction: 0.88`）、修復單行歌詞與進度條微疊（移除 `offset(y: 6)`）、修正封面↔歌詞切換重疊與跳動（`PlayerSleeve` 單一圖片實體＋錯開透明度過渡＋`credits` 位置對齊），點擊進度條上方單行歌詞觸發放大上移切入全螢幕歌詞頁並首幀直接定位於目前演唱句。
  - **徹底修復歌詞翻譯偶發消失 Bug**：將 `LyricsTranslationController` 持久化於 `CurrentTrackLyrics` 並由 `NowPlayingScreen` 注入環境、加入同曲刷新／音質升級保護＋`trackId` 競態取消＋每曲記憶體快取＋±150ms／行索引容錯對齊＋開關一致性自癒。
- **v1.3.48 (Build 68, `7c8d647` → `6742f4f`)**
  - **歌詞翻譯三層架構升級（網易雲人工翻譯優先＋標題清理＋簡轉繁＋上下文機翻備援）**：依序走本地快取 v5 → 網易雲 `tlyric` 人工翻譯（自動濾除 Live/Tour/feat./Remix/Remastered 後綴、2.2 秒超時、中位數時間偏移＋原文對齊、`Hans-Hant` 簡轉繁）→ 整首帶前後文機翻備援（換行／編號／標記多層回退），全程背景執行緒並寫入來源 debug log。
- **v1.3.47 (Build 67, `a8a2e5e` / `a1b9827` → `1452cd3`)**
  - **歌單滾輪 Spotify 兩段式互動風格＋還原歌曲列 16pt 右邊距**：歌曲列恢復標準 16pt 右邊距；滾輪改為緊貼右緣 2.5pt 之 3pt 極細霧白線（靜止 1.3 秒自動淡出），局部 26pt×(滑塊+24pt) 熱區搭配自訂 `PlaylistScrubGestureRecognizer` 讓短按穿透給「•••」，按住／垂直拖曳平滑放大成 7.5pt 霧灰白膠囊＋輕量 Haptic、純 UIKit 零 SwiftUI 重繪。
  - **歌單圓形白底主播放大按鈕狀態同步（直橫一致）**：透過獨立隔離 `PlaylistPlayPauseButton` 偵測是否正在播目前歌單，同步顯示 `pause.fill`/`play.fill`，點擊原地暫停／續播不重頭。
  - **大歌單滑動零卡頓（切歌／開播／音質升級完全不掉幀）**：建立 `TrackPlaybackRegistry`＋`Equatable` 歌曲列＋`hasCurrentSong` 狀態隔離＋`stableRowsMemo`，並將 `NowPlayingArtworkLoader` 鎖屏封面解碼、`WidgetSnapshotObserver` JPEG／IO／WidgetKit、`ReplayObserver` 寫盤與 `prefetchingCovers` 全數移出主執行緒。
- **v1.3.46 (Build 66, `d150603` → `d805bf0`)**
  - **歌單／專輯與播放紀錄頁滾輪「方案 A」好拉優化（純 UIKit 防卡頓）**：保留貼齊最右緣 3pt 極細霧白質感（僅進入歌曲列表區顯示、封面區與不可捲動狀態隱藏並停用觸控）；右側補上 36pt 透明感應熱區（避開橫向安全區／動態島與圓角）並將歌曲列「•••」與「＋」按鈕左移錯開（右側保留 38pt 淨空）；觸碰即無延遲平滑加粗至 6.5pt 並觸發輕量 Haptic 回饋，拖曳直接調整 `UIScrollView.contentOffset.y` 與 `CALayer`，全程零 SwiftUI `@State` 重繪。
  - **歌詞頁翻譯修復、按鈕靠右與雙語同步跟唱**：修復 Google 繁中模型損毀私用區分隔符與內嵌雙語誤判導致「亮白底無譯文」的根因，改以 ASCII 編號標記（`[[[0001]]]`）＋多層備援直接逐句翻譯目前載入歌詞為繁體中文（`zh-TW` / `zh-Hant`，記憶體＋磁碟快取 v4、中文歌自動略過、中央低干擾狀態膠囊）；「A/文」移至控制列最右緣與左側地球分開對齊，加高底部完全遮罩區（56pt 漸層＋54pt 完全透明）杜絕按鈕遮字；繁中譯文左緣對齊原文、緊貼下方 4pt、字級約原文 68%–70%（`23pt`/`21pt` Medium、不透明度 `0.78`），同列綁定時間軸同步逐字高亮／放大／模糊淡出，開關翻譯維持演唱句捲動錨點不亂跳。
- **v1.3.45 (Build 65, `ecb2429` → `2249a3a`)**
  - 歌單內「搜尋此清單」補齊下滑互動收鍵盤、點框外（含橫向左側封面區與列表空白處）收鍵盤／空關鍵字同步關閉搜尋列，以及直橫一致的淡出＋滑動收合動畫。
  - 設定頁「空間音訊」開關移至「音質」區塊中「杜比全景聲 (Dolby Atmos)」正下方、「直接來源串流」上方。
  - 首頁「立即收聽 → 最近播放」實作經典蘋果 Cover Flow 質感（`HomeShelves.swift` 的 `CoverFlowStyle` 集中可調常數，原生 `scrollTransition` + `viewAligned`）。
- **v1.3.42 (Build 62, `bd7222b`)**
  - 直向浮動 TabBar＋MiniPlayer `safeAreaInset` 與鍵盤避讓修復、歌單直向搜尋框防遮擋 `scrollTo("search")` 定位。
  - 首頁「專輯和單曲」下方新增「節慶與季節應景歌單」（國曆／農曆 8 大節慶與四季主題＋每日快取）。
  - 探索頁新增「熱門排行榜」入口與專區（台灣／全球／日韓／飆升榜＋4 小時快取）。

### 待辦項目清單
- [ ] **真機驗證 v1.3.46 (Build 66)**（透過 SideStore 更新）：
  - [ ] 驗證歌單／專輯與播放紀錄頁「方案 A」滾輪（封面區隱藏、歌曲區 3pt 極細霧白、36pt 熱區即拉即跟手＋6.5pt 加粗＋輕量震動、`•••` 不搶觸控、橫向順暢不卡頓且避開動態島與圓角）。
  - [ ] 驗證歌詞頁「A/文」靠右對齊、底部不遮字、英／日／韓／Live 現場版繁中雙語翻譯正常顯示、逐字同步跟唱高亮與開關錨點不亂跳、中文歌略過提示與離線失敗提示。
  - [ ] 驗證設定頁「空間音訊」位置、歌單搜尋收合手勢與直向防遮擋。
- [ ] **Cover Flow 視覺手感微調**：依真機觀感調整 `HomeShelves.swift` 中 `CoverFlowStyle` 的傾角（`36°`）、縮放（`0.84`）、間距（`6pt`）、透視深度（`0.55`）等常數。
- [ ] **確認 SideStore 訂閱來源**：確認已使用 `https://raw.githubusercontent.com/lilbenson/BitChord/refs/heads/custom-ui-1.3.4/custom-source.json` 並正常讀取 v1.3.46 繁中更新日誌。
