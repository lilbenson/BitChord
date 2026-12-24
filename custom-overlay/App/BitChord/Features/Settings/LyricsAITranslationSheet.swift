import BitChordCore
import Lyrics
import SwiftUI

/// Settings sheet for configuring whole-song LLM context-aware lyrics translation.
///
/// Supports Google AI Studio (Gemini API) as the primary provider as well as any OpenAI-compatible
/// endpoint (OpenAI, DeepSeek, OpenRouter, Groq, local Ollama, etc.) with custom Base URL and Model.
/// API keys are stored strictly in iOS Keychain via ``LLMLyricsConfigStore``.
struct LyricsAITranslationSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(PlayerController.self) private var player
    @Environment(\.dismiss) private var dismiss

    var onSaved: ((LLMLyricsConfig) -> Void)?

    @State private var enabled = true
    @State private var provider: LLMLyricsProvider = .gemini
    @State private var apiKey = ""
    @State private var model = ""
    @State private var baseURL = ""
    @State private var revealKey = false
    @State private var showGeminiAdvancedURL = false
    @State private var isTesting = false
    @State private var testStatus: TestStatus?
    @State private var cacheClearedNotice = false
    @State private var loaded = false

    private enum TestStatus: Equatable {
        case success(String)
        case failure(String)
    }

    private var isTC: Bool { LanguageBundle.isTraditionalChinese }

    private var draftConfig: LLMLyricsConfig {
        LLMLyricsConfig(
            enabled: enabled,
            provider: provider,
            apiKey: apiKey,
            baseURL: baseURL,
            model: model
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(isOn: $enabled) {
                        Label(
                            isTC ? "啟用 AI 語境歌詞意譯" : "Enable AI Context Lyrics Translation",
                            systemImage: "sparkles"
                        )
                    }
                    Picker(isTC ? "服務供應商" : "Provider", selection: $provider) {
                        Text("Google Gemini (AI Studio)")
                            .tag(LLMLyricsProvider.gemini)
                        Text(isTC ? "OpenAI 相容端點" : "OpenAI-Compatible API")
                            .tag(LLMLyricsProvider.openAICompatible)
                    }
                } footer: {
                    Text(isTC
                         ? "翻譯順序：本地永久快取 → AI 整首語境意譯（台灣繁體中文流行歌詞語感）→ 未填 Key 或失敗時自動退回機翻兜底。純中文歌會自動跳過，不消耗 API 額度。"
                         : "Priority: Local permanent cache -> Whole-song AI context translation -> Machine translation fallback when unconfigured or unavailable. Chinese songs are skipped automatically.")
                }

                Section {
                    HStack(spacing: 8) {
                        Group {
                            if revealKey {
                                TextField(
                                    provider == .gemini ? "AIza..." : "sk-...",
                                    text: $apiKey
                                )
                            } else {
                                SecureField(
                                    provider == .gemini ? "AIza..." : "sk-...",
                                    text: $apiKey
                                )
                            }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced))

                        Button {
                            revealKey.toggle()
                        } label: {
                            Image(systemName: revealKey ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(revealKey ? (isTC ? "隱藏金鑰" : "Hide key") : (isTC ? "顯示金鑰" : "Show key"))

                        if !apiKey.isEmpty {
                            Button {
                                apiKey = ""
                                testStatus = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.clear)
                        }
                    }

                    HStack(spacing: 6) {
                        Image(systemName: "lock.shield.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(isTC ? "API Key 僅加密儲存於本機 iOS Keychain，不會同步或上傳。"
                                  : "API keys are stored securely in the local iOS Keychain.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("API Key")
                }

                Section {
                    HStack {
                        Text(isTC ? "模型" : "Model")
                            .foregroundStyle(.secondary)
                        TextField(provider.defaultModel, text: $model)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(.body, design: .monospaced))
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(provider.suggestedModels, id: \.self) { candidate in
                                let selected = draftConfig.effectiveModel == candidate
                                Button {
                                    model = candidate
                                    testStatus = nil
                                } label: {
                                    Text(candidate)
                                        .font(.caption.monospaced())
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(
                                            Capsule()
                                                .fill(selected ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.08))
                                        )
                                        .foregroundStyle(selected ? Color.accentColor : Color.primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    if provider == .openAICompatible {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(isTC ? "端點網址（Base URL）" : "Endpoint Base URL")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField(provider.defaultBaseURL, text: $baseURL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                                .font(.system(.callout, design: .monospaced))
                        }
                    } else {
                        DisclosureGroup(isTC ? "進階：自訂 Gemini 端點網址" : "Advanced: Custom Gemini Base URL", isExpanded: $showGeminiAdvancedURL) {
                            TextField(provider.defaultBaseURL, text: $baseURL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                                .font(.system(.callout, design: .monospaced))
                        }
                        .font(.subheadline)
                    }
                } header: {
                    Text(isTC ? "模型與端點設定" : "Model & Endpoint")
                } footer: {
                    if provider == .gemini {
                        Text(isTC
                             ? "留空將自動使用預設模型 \(provider.defaultModel)（速度約 1.5–2.5 秒、語感自然）。"
                             : "Leave blank to use \(provider.defaultModel).")
                    } else {
                        Text(isTC
                             ? "支援任何 OpenAI Chat Completions 相容服務（如 OpenAI、DeepSeek、OpenRouter、Groq、Ollama），端點留空預設使用 \(provider.defaultBaseURL)。"
                             : "Works with any OpenAI Chat Completions API (OpenAI, DeepSeek, OpenRouter, Groq, Ollama). Leave blank for \(provider.defaultBaseURL).")
                    }
                }

                Section {
                    Button {
                        runConnectionTest()
                    } label: {
                        HStack {
                            Label(isTC ? "測試連線" : "Test Connection", systemImage: "bolt.horizontal.circle")
                            Spacer()
                            if isTesting {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isTesting || apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let testStatus {
                        switch testStatus {
                        case .success(let message):
                            Label(message, systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                        case .failure(let message):
                            Label(message, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }

                Section {
                    Button(role: .destructive) {
                        clearTranslationCache()
                    } label: {
                        Label(
                            isTC ? "清除歌詞翻譯快取" : "Clear Lyrics Translation Cache",
                            systemImage: "trash"
                        )
                    }
                    if cacheClearedNotice {
                        Label(
                            isTC ? "已清除所有歌詞翻譯快取，下次點擊翻譯將重新生成。"
                                 : "Lyrics translation cache cleared.",
                            systemImage: "checkmark.circle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                } footer: {
                    Text(isTC
                         ? "每首歌翻譯完成後會永久快取於本機以秒開省額度；更換模型或想重翻時可在此清除。"
                         : "Completed translations are cached locally for instant reuse. Clear here to re-translate with a new model.")
                }
            }
            .navigationTitle(isTC ? "AI 歌詞翻譯" : "AI Lyrics Translation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.done) {
                        saveConfigAndNotify(dismissAfter: true)
                    }
                    .fontWeight(.semibold)
                }
            }
            .task {
                guard !loaded else { return }
                let initial = await Task.detached(priority: .userInitiated) {
                    LLMLyricsConfigStore.shared.currentConfig()
                }.value
                enabled = initial.enabled
                provider = initial.provider
                apiKey = initial.apiKey
                model = initial.model
                baseURL = initial.baseURL
                showGeminiAdvancedURL = initial.provider == .gemini && !initial.baseURL.isEmpty
                loaded = true
            }
            .onChange(of: provider) { _, newProvider in
                guard loaded else { return }
                testStatus = nil
                Task {
                    let stored = await Task.detached(priority: .userInitiated) {
                        LLMLyricsConfigStore.shared.config(for: newProvider)
                    }.value
                    apiKey = stored.apiKey
                    model = stored.model
                    baseURL = stored.baseURL
                    showGeminiAdvancedURL = newProvider == .gemini && !stored.baseURL.isEmpty
                }
            }
        }
        .inAppLayoutDirection()
    }

    private func saveConfigAndNotify(dismissAfter: Bool = false) {
        let toSave = draftConfig
        Task {
            await Task.detached(priority: .userInitiated) {
                LLMLyricsConfigStore.shared.save(toSave)
            }.value
            onSaved?(toSave)
            if dismissAfter { dismiss() }
        }
    }

    private func runConnectionTest() {
        let configToTest = draftConfig
        saveConfigAndNotify(dismissAfter: false)
        isTesting = true
        testStatus = nil
        Task {
            let result = await LLMLyricsClient.testConnection(config: configToTest)
            isTesting = false
            switch result {
            case .success(let info):
                testStatus = .success(
                    isTC
                        ? "連線成功（\(info.model)，\(info.elapsedMs) ms）"
                        : "Connected (\(info.model), \(info.elapsedMs) ms)"
                )
            case .failure(let error):
                testStatus = .failure(error.localizedDescription)
            }
        }
    }

    private func clearTranslationCache() {
        Task {
            await LyricsTranslator.shared.clearCache()
            app.currentLyrics.translation.clearMemoryCache()
            cacheClearedNotice = true
            player.notice = QueueNotice(
                message: isTC ? "已清除歌詞翻譯快取" : "Lyrics translation cache cleared",
                symbol: "trash"
            )
        }
    }
}
