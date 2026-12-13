# BitChord (`custom-ui-1.3.4`) 開發與建置規範

1. **所有修改一律同步寫入 `custom-overlay/`：**
   - 本分支底版為 1.0.2（commit `390b05884987c018b2efffaef535a92d9f3d9999`），打包時 `scripts/build-custom-ipa.sh` 會將 `custom-overlay/` 覆蓋到原版上。
   - 所有 Swift、UI、邏輯、資源或測試修改，一律同步寫入 `custom-overlay/` 內對應的完整路徑。
   - **嚴禁使用 `try! NSRegularExpression`**（亦禁止以 `preconditionFailure` 初始化正則表達式），所有正則必須採安全建構並提供安全 fallback，且使用 ICU 合法語法（不可在 Swift raw string 內寫 `\u{...}`）。

2. **預設推送不觸發 Codemagic 編譯（並同步更新 `CHANGELOG.md`）：**
   - 每次修改功能或修復 Bug 時，順手將當次改動以簡潔的繁體中文條列寫入根目錄 `CHANGELOG.md` 最上方的 `## [Unreleased]` 區塊，供下次打包自動生成 SideStore 更新說明並歸檔。
   - 每次完成程式碼修改後，自動 `git add`、`git commit`（commit 訊息結尾加上 `[skip ci]`）並執行：
     ```bash
     git fetch origin refs/heads/custom-ui-1.3.4:refs/remotes/origin/custom-ui-1.3.4
     git rebase refs/remotes/origin/custom-ui-1.3.4
     git push origin HEAD:refs/heads/custom-ui-1.3.4
     ```
   - **預設不觸發 Codemagic 編譯**，方便使用者連續追加多個修改想法而不浪費建置額度。
   - **嚴禁將 `.env`、`.cm_last_build` 或任何 API Token 提交或推送至 GitHub。**

3. **僅在明確要求打包時執行自動砍舊＋建置腳本：**
   - 只有當使用者輸入「**打包**」、「**編譯**」或「**build**」時，才執行：
     ```bash
     python scripts/cm_build.py
     ```
   - 該腳本會自動取消 `.cm_last_build` 紀錄中尚未完成的舊建置，並啟動 `build-custom-ipa`（`custom-ui-1.3.4` 分支）的最新 IPA 編譯，同時輸出 Codemagic 建置網址。
